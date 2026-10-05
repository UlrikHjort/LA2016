-- ***************************************************************************
--                      LogicBridge GUI - Channel Decoders Body
--
--           Copyright (C) 2026 By Ulrik Hørlyk Hjort
--
-- Permission is hereby granted, free of charge, to any person obtaining
-- a copy of this software and associated documentation files (the
-- "Software"), to deal in the Software without restriction, including
-- without limitation the rights to use, copy, modify, merge, publish,
-- distribute, sublicense, and/or sell copies of the Software, and to
-- permit persons to whom the Software is furnished to do so, subject to
-- the following conditions:
--
-- The above copyright notice and this permission notice shall be
-- included in all copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
-- EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
-- MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
-- NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
-- LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
-- OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
-- WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
-- ***************************************************************************

with Ada.Characters.Handling;
with Ada.Containers.Vectors;
with Ada.Strings.Fixed;      use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;  use Ada.Strings.Unbounded;

with GNATCOLL.JSON;          use GNATCOLL.JSON;

with Gtk.Box;                use Gtk.Box;
with Gtk.Cell_Renderer_Text; use Gtk.Cell_Renderer_Text;
with Gtk.Check_Button;       use Gtk.Check_Button;
with Gtk.Combo_Box_Text;     use Gtk.Combo_Box_Text;
with Gtk.Dialog;             use Gtk.Dialog;
with Gtk.Editable;
with Gtk.Enums;              use Gtk.Enums;
with Gtk.GEntry;             use Gtk.GEntry;
with Gtk.Grid;               use Gtk.Grid;
with Gtk.Label;              use Gtk.Label;
with Gtk.List_Store;         use Gtk.List_Store;
with Gtk.Menu;               use Gtk.Menu;
with Gtk.Menu_Item;          use Gtk.Menu_Item;
with Gtk.Scrolled_Window;    use Gtk.Scrolled_Window;
with Gtk.Separator_Menu_Item;
with Gtk.Spin_Button;        use Gtk.Spin_Button;
with Gtk.Tree_Model;         use Gtk.Tree_Model;
with Gtk.Tree_Selection;     use Gtk.Tree_Selection;
with Gtk.Tree_View;          use Gtk.Tree_View;
with Gtk.Tree_View_Column;   use Gtk.Tree_View_Column;
with Gtk.Widget;             use Gtk.Widget;

with Gui_Client;
with Wave_View;
with Widgets;                use Widgets;

package body Decoders is

   subtype Channel is Natural range 0 .. 15;

   Parent   : Gtk.Window.Gtk_Window;
   Reporter : Report_Handler;
   Format   : Unbounded_String := To_Unbounded_String ("hex");

   --  Each channel's decoder: its "decode" request, or JSON_Null
   Requests : array (Channel) of JSON_Value := (others => JSON_Null);
   --  And its items: the reply's "items", or JSON_Null
   Results  : array (Channel) of JSON_Value := (others => JSON_Null);

   function Img (N : Integer) return String is
     (Trim (N'Image, Ada.Strings.Left));

   function Upper (S : String) return String
     renames Ada.Characters.Handling.To_Upper;

   --  A protocol as people write it: "onewire" is 1-Wire
   function Name (Protocol : String) return String is
     (if Protocol = "onewire" then "1-Wire" else Upper (Protocol));

   procedure Report (Text : String) is
   begin
      if Reporter /= null then
         Reporter (Text);
      end if;
   end Report;

   --  Members of a stored request, with defaults
   function Int (R : JSON_Value; Name : String; Default : Integer)
     return Integer is
     (if Kind (R) = JSON_Object_Type and then Has_Field (R, Name)
         and then Kind (Get (R, Name)) = JSON_Int_Type
      then Get (R, Name) else Default);

   function Str (R : JSON_Value; Name : String; Default : String)
     return String is
     (if Kind (R) = JSON_Object_Type and then Has_Field (R, Name)
      then Get (R, Name) else Default);

   function Bool (R : JSON_Value; Name : String; Default : Boolean)
     return Boolean is
     (if Kind (R) = JSON_Object_Type and then Has_Field (R, Name)
      then Get (R, Name) else Default);

   -- -------------------------------------------------------------------------
   --  Showing the items
   -- -------------------------------------------------------------------------

   --  The table
   Col_Time  : constant := 0;
   Col_Ch    : constant := 1;
   Col_Type  : constant := 2;
   Col_Value : constant := 3;
   Col_Text  : constant := 4;
   Col_First : constant := 5;
   Col_Last  : constant := 6;

   Max_Rows : constant := 20_000;   --  more would make the table slow

   List_Box  : Gtk_Vbox;
   Find      : Gtk_GEntry;
   Count     : Gtk_Label;
   Store     : Gtk_List_Store;
   List      : Gtk_Tree_View;
   Filling   : Boolean := False;   --  the table is being filled: no zooming

   --  An item of any decoder, as the table and the CSV file show it
   type Row is record
      First, Last : Natural;
      Ch          : Channel;
      Value       : Integer;            --  -1: none (a start or stop)
      Kind        : Unbounded_String;
      Hex         : Unbounded_String;
      Text        : Unbounded_String;
      Found       : Boolean := True;    --  by the search
   end record;
   package Row_Vectors is new Ada.Containers.Vectors (Positive, Row);
   function Earlier (L, R : Row) return Boolean is (L.First < R.First);
   package Sorting is new Row_Vectors.Generic_Sorting ("<" => Earlier);
   All_Rows : Row_Vectors.Vector;

   Hex_Digits : constant String := "0123456789ABCDEF";

   function Hex_Image (V : Natural; Digits_Wanted : Natural := 0) return String is
      N : constant Positive :=
        (if Digits_Wanted > 0 then Digits_Wanted
         elsif V > 16#FFFF# then 8 elsif V > 255 then 4 else 2);
      S : String (1 .. N);
      X : Natural := V;
   begin
      for I in reverse S'Range loop
         S (I) := Hex_Digits (X mod 16 + 1);
         X := X / 16;
      end loop;
      return S;
   end Hex_Image;

   function Lower (S : String) return String
     renames Ada.Characters.Handling.To_Lower;

   --  The items of all decoders, in order of time
   procedure Collect is
   begin
      All_Rows.Clear;
      for R of Results loop
         if Kind (R) = JSON_Array_Type then
            declare
               A : constant JSON_Array := Get (R);
            begin
               for I in 1 .. Length (A) loop
                  declare
                     It : constant JSON_Value := Get (A, I);
                     K  : constant String := Get (It, "k");
                     Rw : Row;
                  begin
                     Rw.First := Get (It, "s");
                     Rw.Last  := Get (It, "e");
                     Rw.Ch    := Get (It, "ch");
                     Rw.Value := (if Has_Field (It, "v") then Get (It, "v")
                                  else -1);
                     Rw.Kind  := To_Unbounded_String
                       (K
                        & (if Has_Field (It, "n")
                           then Integer'(Get (It, "n"))'Image else "")
                        & (if Has_Field (It, "ext") and then Boolean'(Get (It, "ext"))
                           then " extended" else "")
                        & (if Has_Field (It, "rtr") and then Boolean'(Get (It, "rtr"))
                           then " remote" else "")
                        & (if Has_Field (It, "rw")
                           then (if String'(Get (It, "rw")) = "r" then " read"
                                 else " write") else "")
                        & (if Has_Field (It, "lr")
                           then (if String'(Get (It, "lr")) = "l" then " left"
                                 else " right") else ""));
                     if Rw.Value >= 0 then
                        --  A WS2812 colour as RRGGBB, whatever it is
                        Rw.Hex := To_Unbounded_String
                          (Hex_Image (Rw.Value, (if K = "led" then 6 else 0)));
                        if Rw.Value in 32 .. 126 and then K = "data" then
                           Append (Rw.Text, Character'Val (Rw.Value));
                        elsif Rw.Value = 13 and then K = "data" then
                           Append (Rw.Text, "\r");
                        elsif Rw.Value = 10 and then K = "data" then
                           Append (Rw.Text, "\n");
                        end if;
                     end if;
                     if Has_Field (It, "ack")
                       and then not Boolean'(Get (It, "ack"))
                     then
                        Append (Rw.Text, (if Length (Rw.Text) > 0 then "  "
                                          else "")
                                & (if K = "reset" then "no device answered"
                                   else "not acknowledged"));
                     end if;
                     if Has_Field (It, "err") then
                        Append (Rw.Text, (if Length (Rw.Text) > 0 then "  "
                                          else "") & String'(Get (It, "err"))
                                & " error");
                     end if;
                     All_Rows.Append (Rw);
                  end;
               end loop;
            end;
         end if;
      end loop;
      Sorting.Sort (All_Rows);
   end Collect;

   --  Mark the rows the search finds: those with the text in their type,
   --  value or text, and those of a run of data on one channel that
   --  spells it, as characters ("Hello") or as hex bytes ("48 65 6C")
   procedure Search is
      Query : constant String :=
        (if Find = null then "" else Trim (Find.Get_Text, Ada.Strings.Both));
      Q     : constant String := Lower (Query);

      --  The query as bytes, if it is hex bytes: "48 65" or "4865"
      function As_Bytes return String is
         Result : Unbounded_String;
         I      : Natural := Query'First;
      begin
         while I <= Query'Last loop
            if Query (I) = ' ' then
               I := I + 1;
            elsif I < Query'Last
              and then Ada.Characters.Handling.Is_Hexadecimal_Digit (Query (I))
              and then Ada.Characters.Handling.Is_Hexadecimal_Digit
                         (Query (I + 1))
            then
               Append (Result, Character'Val
                 (Natural'Value ("16#" & Query (I .. I + 1) & "#")));
               I := I + 2;
            else
               return "";
            end if;
         end loop;
         return To_String (Result);
      end As_Bytes;

      --  Runs of data on channel Ch that spell Pattern
      procedure Find_Runs (Ch : Channel; Pattern : String;
                           Any_Case : Boolean) is
         Chars : Unbounded_String;
         Index_Of : array (1 .. Natural (All_Rows.Length)) of Natural;
         N     : Natural := 0;
         From  : Natural := 1;
      begin
         for I in 1 .. Natural (All_Rows.Length) loop
            if All_Rows (I).Ch = Ch and then All_Rows (I).Value >= 0
              and then To_String (All_Rows (I).Kind) (1 .. 4) = "data"
            then
               N := N + 1;
               Index_Of (N) := I;
               Append (Chars, Character'Val (All_Rows (I).Value mod 256));
            end if;
         end loop;
         declare
            Text : constant String :=
              (if Any_Case then Lower (To_String (Chars))
               else To_String (Chars));
         begin
            loop
               From := Index (Text, Pattern, From);
               exit when From = 0;
               for K in From .. From + Pattern'Length - 1 loop
                  declare
                     Rw : Row := All_Rows (Index_Of (K));
                  begin
                     Rw.Found := True;
                     All_Rows.Replace_Element (Index_Of (K), Rw);
                  end;
               end loop;
               From := From + 1;
               exit when From > Text'Last;
            end loop;
         end;
      end Find_Runs;
   begin
      for I in 1 .. Natural (All_Rows.Length) loop
         declare
            Rw : Row := All_Rows (I);
         begin
            Rw.Found := Q = ""
              or else Index (Lower (To_String (Rw.Kind) & " "
                                    & To_String (Rw.Hex) & " "
                                    & To_String (Rw.Text)), Q) > 0;
            All_Rows.Replace_Element (I, Rw);
         end;
      end loop;
      if Q'Length >= 2 then
         for Ch in Channel loop
            if Kind (Requests (Ch)) = JSON_Object_Type then
               Find_Runs (Ch, Q, Any_Case => True);
               if As_Bytes'Length >= 2 then
                  Find_Runs (Ch, As_Bytes, Any_Case => False);
               end if;
            end if;
         end loop;
      end if;
   end Search;

   procedure Fill_List is
      Iter   : Gtk_Tree_Iter;
      Total  : constant Natural := Natural (All_Rows.Length);
      Found  : Natural := 0;
      Listed : Natural := 0;
   begin
      if Store = null then
         return;
      end if;
      Search;
      Filling := True;
      Store.Clear;
      for Rw of All_Rows loop
         if Rw.Found then
            Found := Found + 1;
            if Listed < Max_Rows then
               Listed := Listed + 1;
               Store.Append (Iter);
               Store.Set (Iter, Col_Time,
                          Wave_View.Time_Text (Wave_View.Time_Of (Rw.First)));
               Store.Set (Iter, Col_Ch, Wave_View.Channel_Label (Rw.Ch));
               Store.Set (Iter, Col_Type, To_String (Rw.Kind));
               Store.Set (Iter, Col_Value, To_String (Rw.Hex));
               Store.Set (Iter, Col_Text, To_String (Rw.Text));
               Store.Set (Iter, Col_First, Gint (Rw.First));
               Store.Set (Iter, Col_Last, Gint (Rw.Last));
            end if;
         end if;
      end loop;
      Filling := False;
      Count.Set_Text
        ((if Found = Total then Img (Total) & " items"
          else Img (Found) & " of " & Img (Total) & " items")
         & (if Found > Listed then "; the first " & Img (Listed) & " listed"
            else "") & ".  Choose one to see it.");
      if Total > 0 then
         List_Box.Show_All;
      else
         List_Box.Hide;
      end if;
   end Fill_List;

   procedure Show is
      All_Items : JSON_Array;
   begin
      for R of Results loop
         if Kind (R) = JSON_Array_Type then
            declare
               A : constant JSON_Array := Get (R);
            begin
               for I in 1 .. Length (A) loop
                  Append (All_Items, Get (A, I));
               end loop;
            end;
         end if;
      end loop;
      Wave_View.Set_Decoded (All_Items, To_String (Format));
      Collect;
      Fill_List;
   end Show;

   procedure On_Select (Self : access Gtk_Tree_Selection_Record'Class) is
      Model : Gtk_Tree_Model;
      Iter  : Gtk_Tree_Iter;
   begin
      if Filling then
         return;
      end if;
      Self.Get_Selected (Model, Iter);
      if Iter /= Null_Iter then
         Wave_View.Zoom_To (Natural (Get_Int (Model, Iter, Col_First)),
                            Natural (Get_Int (Model, Iter, Col_Last)) + 1);
      end if;
   end On_Select;

   procedure On_Find (Self : Gtk.Editable.Gtk_Editable) is
      pragma Unreferenced (Self);
   begin
      Fill_List;
   end On_Find;

   function Create_List return Gtk_Widget is
      Scroll : Gtk_Scrolled_Window;
      Row    : Gtk_Hbox;
      Titles : constant array (Col_Time .. Col_Text) of String (1 .. 7) :=
        ("Time   ", "Channel", "Type   ", "Value  ", "       ");
      Dummy  : Gint;
   begin
      Gtk_New_Vbox (List_Box, Spacing => 2);
      Gtk_New_Hbox (Row, Spacing => 6);
      Row.Pack_Start (New_Label ("Find"), Expand => False, Padding => 4);
      Gtk_New (Find);
      Find.Set_Width_Chars (24);
      Find.Set_Tooltip_Text
        ("Text in a type or value, a text the data spells (Hello), or hex "
         & "bytes in a row (48 65 6C)");
      Gtk.Editable.On_Changed (+Find, On_Find'Access);
      Row.Pack_Start (Find, Expand => False);
      Count := New_Label ("");
      Row.Pack_Start (Count, Expand => False);
      List_Box.Pack_Start (Row, Expand => False);

      Gtk_New (Store, (Col_Time .. Col_Text => GType_String,
                       Col_First | Col_Last => GType_Int));
      Gtk_New (List, +Store);
      for C in Titles'Range loop
         declare
            Column : Gtk_Tree_View_Column;
            Cell   : Gtk_Cell_Renderer_Text;
         begin
            Gtk_New (Column);
            Column.Set_Title (Trim (Titles (C), Ada.Strings.Right));
            Gtk_New (Cell);
            Column.Pack_Start (Cell, True);
            Column.Add_Attribute (Cell, "text", Gint (C));
            Dummy := List.Append_Column (Column);
         end;
      end loop;
      List.Get_Selection.On_Changed (On_Select'Access);
      Gtk_New (Scroll);
      Scroll.Set_Policy (Policy_Never, Policy_Automatic);
      Scroll.Set_Size_Request (-1, 170);
      Scroll.Add (List);
      List_Box.Pack_Start (Scroll, Expand => True, Fill => True);
      return Gtk_Widget (List_Box);
   end Create_List;

   procedure After_Show is
   begin
      if All_Rows.Is_Empty then
         List_Box.Hide;
      end if;
   end After_Show;

   procedure Labels_Changed is
   begin
      Fill_List;
   end Labels_Changed;

   procedure Save_CSV (File_Name : String) is
      Data : Unbounded_String;

      function Quoted (S : String) return String is
         R : Unbounded_String;
      begin
         for C of S loop
            Append (R, (if C = '"' then """""" else (1 => C)));
         end loop;
         return """" & To_String (R) & """";
      end Quoted;
   begin
      Append (Data, "time_s,first_sample,last_sample,channel,type,value_hex,"
              & "value,text" & ASCII.LF);
      for Rw of All_Rows loop
         if Rw.Found then
            Append (Data,
                    Trim (Long_Float'Image (Wave_View.Time_Of (Rw.First)),
                          Ada.Strings.Left)
                    & "," & Img (Rw.First) & "," & Img (Rw.Last) & ","
                    & Quoted (Wave_View.Channel_Label (Rw.Ch)) & ","
                    & Quoted (To_String (Rw.Kind)) & ","
                    & To_String (Rw.Hex) & ","
                    & (if Rw.Value >= 0 then Img (Rw.Value) else "") & ","
                    & Quoted (To_String (Rw.Text)) & ASCII.LF);
         end if;
      end loop;
      Write_File (File_Name, To_String (Data));
   end Save_CSV;

   -- -------------------------------------------------------------------------
   --  Running decoders, one at a time
   -- -------------------------------------------------------------------------

   Queue   : array (Channel) of Boolean := (others => False);
   Running : Integer := -1;   --  the channel whose request is out
   Summary : Unbounded_String;

   procedure Next;

   procedure On_Decoded (Reply : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
      Ch : constant Integer := Running;
   begin
      Running := -1;
      if Ch in Channel and then Kind (Requests (Ch)) = JSON_Object_Type then
         if Get (Reply, "ok") then
            Results (Ch) := Get (Reply, "items");
            Append (Summary, (if Length (Summary) > 0 then ", " else "")
                    & "D" & Img (Ch) & " "
                    & Name (Str (Requests (Ch), "protocol", "")) & ":"
                    & Integer'Image (Length (JSON_Array'(Get (Reply, "items"))))
                    & (if Get (Reply, "truncated") then "+" else ""));
         else
            Results (Ch) := JSON_Null;
            Append (Summary, (if Length (Summary) > 0 then ", " else "")
                    & "D" & Img (Ch) & ": " & String'(Get (Reply, "error")));
         end if;
         Show;
      end if;
      Next;
   end On_Decoded;

   procedure Next is
   begin
      if Running >= 0 then
         return;   --  On_Decoded goes on
      end if;
      for Ch in Channel loop
         if Queue (Ch) then
            Queue (Ch) := False;
            if Kind (Requests (Ch)) = JSON_Object_Type then
               Running := Ch;
               Gui_Client.Request ("decode", Requests (Ch), On_Decoded'Access);
               return;
            end if;
         end if;
      end loop;
      if Length (Summary) > 0 then
         Report ("Decoded " & To_String (Summary) & " items");
         Summary := Null_Unbounded_String;
      end if;
   end Next;

   procedure Run (Ch : Channel) is
   begin
      Queue (Ch) := True;
      Next;
   end Run;

   procedure Run_All is
   begin
      Results := (others => JSON_Null);
      Show;
      for Ch in Channel loop
         Queue (Ch) := Kind (Requests (Ch)) = JSON_Object_Type;
      end loop;
      Next;
   end Run_All;

   --  The members of decode requests that name channels
   type Name_List is array (Positive range <>) of String (1 .. 4);
   Line_Names : constant Name_List :=
     ("ch  ", "sda ", "scl ", "clk ", "data", "cs  ", "bclk", "ws  ");

   --  The trigger on decoded data: the channel, and what to find, as text
   --  or as hex values ("41 72 64", "0x123")
   Match_Ch   : Integer := -1;
   Match_Text : Unbounded_String;
   Match_Hex  : Boolean := False;

   --  The values to find; empty if the hex text is not hex
   function Match_Values return JSON_Array is
      Result : JSON_Array;
      T      : constant String := To_String (Match_Text);
      I      : Natural := T'First;
   begin
      if not Match_Hex then
         for C of T loop
            Append (Result, Create (Integer'(Character'Pos (C))));
         end loop;
         return Result;
      end if;
      while I <= T'Last loop
         if T (I) = ' ' or else T (I) = ',' then
            I := I + 1;
         else
            declare
               J : Natural := I;
            begin
               while J <= T'Last and then T (J) /= ' ' and then T (J) /= ',' loop
                  J := J + 1;
               end loop;
               declare
                  Word : constant String := T (I .. J - 1);
                  Hex  : constant String :=
                    (if Word'Length > 2 and then (Word (Word'First + 1) = 'x'
                       or else Word (Word'First + 1) = 'X')
                     then Word (Word'First + 2 .. Word'Last) else Word);
               begin
                  Append (Result, Create (Integer'(Integer'Value ("16#" & Hex & "#"))));
               exception
                  when Constraint_Error =>
                     return Empty_Array;
               end;
               I := J;
            end;
         end if;
      end loop;
      return Result;
   end Match_Values;

   procedure Show_Match is
   begin
      for Ch in Channel loop
         Wave_View.Set_Match
           (Ch, (if Ch = Match_Ch then To_String (Match_Text) else ""));
      end loop;
   end Show_Match;

   function Match_Request return JSON_Value is
      Result : constant JSON_Value := Create_Object;
      Values : constant JSON_Array := Match_Values;
   begin
      if Match_Ch not in Channel or else Kind (Requests (Match_Ch)) /= JSON_Object_Type
        or else Length (Values) = 0
      then
         return JSON_Null;
      end if;
      Set_Field (Result, "decoder", Requests (Match_Ch));
      Set_Field (Result, "values", Values);
      return Result;
   end Match_Request;

   function Match_Setup return JSON_Value is
      Result : constant JSON_Value := Create_Object;
   begin
      if Match_Ch not in Channel then
         return JSON_Null;
      end if;
      Set_Field (Result, "ch", Match_Ch);
      Set_Field (Result, "text", To_String (Match_Text));
      Set_Field (Result, "hex", Match_Hex);
      return Result;
   end Match_Setup;

   procedure Load_Match (Setup : JSON_Value) is
   begin
      Match_Ch := -1;
      if Kind (Setup) = JSON_Object_Type and then Has_Field (Setup, "ch") then
         Match_Ch := Get (Setup, "ch");
         Match_Text := To_Unbounded_String (Str (Setup, "text", ""));
         Match_Hex := Bool (Setup, "hex", False);
      end if;
      Show_Match;
   end Load_Match;

   function Used_Channels return Interfaces.Unsigned_16 is
      use type Interfaces.Unsigned_16;
      Mask : Interfaces.Unsigned_16 := 0;

      procedure Line (Req : JSON_Value; Name : String) is
         Ch : constant Integer := Int (Req, Name, -1);
      begin
         if Ch in Channel then
            Mask := Mask or Interfaces.Shift_Left (1, Ch);
         end if;
      end Line;
   begin
      for R of Requests loop
         if Kind (R) = JSON_Object_Type then
            for Name of Line_Names loop
               Line (R, Ada.Strings.Fixed.Trim (Name, Ada.Strings.Right));
            end loop;
         end if;
      end loop;
      return Mask;
   end Used_Channels;

   procedure Remove (Ch : Channel) is
   begin
      if Ch = Match_Ch then
         Match_Ch := -1;
         Show_Match;
      end if;
      Requests (Ch) := JSON_Null;
      Results (Ch) := JSON_Null;
      Wave_View.Set_Tag (Ch, "");
      Show;
   end Remove;

   procedure Remove_All is
   begin
      for Ch in Channel loop
         Remove (Ch);
      end loop;
   end Remove_All;

   function Tag (Req : JSON_Value) return String is
     (Name (Str (Req, "protocol", ""))
      & (if Str (Req, "role", "") /= "" then " " & Str (Req, "role", "")
         else ""));

   function Setup return JSON_Array is
      Result : JSON_Array;
   begin
      for R of Requests loop
         if Kind (R) = JSON_Object_Type then
            Append (Result, R);
         end if;
      end loop;
      return Result;
   end Setup;

   --  The channel a decoder belongs to: the one carrying its data
   function Data_Channel (Req : JSON_Value) return Integer is
     (if Str (Req, "protocol", "") in "uart" | "onewire" | "can" | "ws2812"
      then Int (Req, "ch", -1)
      elsif Str (Req, "protocol", "") = "i2c" then Int (Req, "sda", -1)
      else Int (Req, "data", -1));

   procedure Load (Requests : JSON_Array) is
   begin
      Remove_All;
      for I in 1 .. Length (Requests) loop
         declare
            Req : constant JSON_Value := Get (Requests, I);
            Ch  : constant Integer := Data_Channel (Req);
         begin
            if Ch in Channel then
               Decoders.Requests (Ch) := Req;
               Wave_View.Set_Tag (Ch, Tag (Req));
            end if;
         end;
      end loop;
   end Load;

   procedure Set_Format (Format : String) is
   begin
      Decoders.Format := To_Unbounded_String (Format);
      Show;
   end Set_Format;

   -- -------------------------------------------------------------------------
   --  The settings dialogs
   -- -------------------------------------------------------------------------

   --  A choice of channel, D0 .. D15
   function Channel_Choice (Value : Integer) return Gtk_Combo_Box_Text is
      C : constant Gtk_Combo_Box_Text :=
        New_Combo ("D0|D1|D2|D3|D4|D5|D6|D7|D8|D9|D10|D11|D12|D13|D14|D15");
   begin
      C.Set_Active (Gint (Integer'Max (0, Integer'Min (15, Value))));
      return C;
   end Channel_Choice;

   function Chosen (C : Gtk_Combo_Box_Text) return Integer is
     (Integer (C.Get_Active));

   function Combo (Items : String; Active : String) return Gtk_Combo_Box_Text
   is
      C     : constant Gtk_Combo_Box_Text := New_Combo (Items);
      First : Positive := Items'First;
      N     : Gint := 0;
   begin
      C.Set_Active (0);
      for I in Items'Range loop
         if Items (I) = '|' or else I = Items'Last then
            if Items (First .. (if Items (I) = '|' then I - 1 else I)) = Active
            then
               C.Set_Active (N);
            end if;
            First := I + 1;
            N := N + 1;
         end if;
      end loop;
      return C;
   end Combo;

   function Check (Label : String; On : Boolean) return Gtk_Check_Button is
      C : Gtk_Check_Button;
   begin
      Gtk_New (C, Label);
      C.Set_Active (On);
      return C;
   end Check;

   function Value (S : Gtk_Spin_Button) return Integer is
     (Integer (S.Get_Value));

   --  Ask for the settings of Protocol on channel Ch, starting from the
   --  channel's decoder if it has one of that protocol.  The request, or
   --  JSON_Null if cancelled.
   Can_Rates : constant array (1 .. 5) of access constant String :=
     (new String'("125000"), new String'("250000"), new String'("500000"),
      new String'("800000"), new String'("1000000"));

   function Ask (Ch : Channel; Protocol : String) return JSON_Value is
      Old    : constant JSON_Value :=
        (if Str (Requests (Ch), "protocol", "") = Protocol
         then Requests (Ch) else JSON_Null);
      Dialog : Gtk_Dialog;
      Grid   : constant Gtk_Grid := Row_Grid;
      Row    : Gint := 0;
      Req    : constant JSON_Value := Create_Object;
      Ok     : Boolean;
      Ignore : Gtk_Widget;

      --  Channels next to Ch: Ch - 1, Ch - 2, else above it
      function Near (Offset : Positive) return Integer is
        (if Ch >= Offset then Ch - Offset else Ch + Offset);

      procedure Add (Label : String; W : access Gtk_Widget_Record'Class) is
      begin
         Grid.Attach (New_Label (Label), 0, Row);
         Grid.Attach (W, 1, Row);
         Row := Row + 1;
      end Add;

      procedure Finish is
      begin
         Grid.Set_Row_Spacing (6);
         Grid.Set_Column_Spacing (12);
         Grid.Set_Border_Width (12);
         Dialog.Get_Content_Area.Pack_Start (Grid);
         Ignore := Dialog.Add_Button ("Cancel", Gtk_Response_Cancel);
         Ignore := Dialog.Add_Button ("Decode", Gtk_Response_OK);
         Dialog.Set_Default_Response (Gtk_Response_OK);
         Dialog.Show_All;
         Ok := Dialog.Run = Gtk_Response_OK;
      end Finish;
   begin
      Gtk_New (Dialog, "Decode D" & Img (Ch) & " as " & Name (Protocol),
               Parent, Modal or Destroy_With_Parent);
      Set_Field (Req, "protocol", Protocol);

      if Protocol = "uart" then
         declare
            Baud   : Gtk_GEntry;
            Bits   : constant Gtk_Spin_Button := New_Spin (5.0, 9.0, 1.0, 0);
            Parity : constant Gtk_Combo_Box_Text :=
              Combo ("none|even|odd", Str (Old, "parity", "none"));
            Stop   : constant Gtk_Combo_Box_Text :=
              Combo ("1|1.5|2", (case Int (Old, "stop", 1) is
                                    when 2 => "2", when others => "1"));
            Inv    : constant Gtk_Check_Button :=
              Check ("Inverted (idle low)", Bool (Old, "inverted", False));
         begin
            Gtk_New (Baud);
            Baud.Set_Text (Img (Int (Old, "baud", 115_200)));
            Baud.Set_Activates_Default (True);
            Bits.Set_Value (Gdouble (Int (Old, "bits", 8)));
            Add ("RX", New_Label ("D" & Img (Ch)));
            Add ("Baud rate", Baud);
            Add ("Data bits", Bits);
            Add ("Parity", Parity);
            Add ("Stop bits", Stop);
            Add ("", Inv);
            Finish;
            if Ok then
               Set_Field (Req, "ch", Ch);
               Set_Field (Req, "baud", Integer'Value (Baud.Get_Text));
               Set_Field (Req, "bits", Value (Bits));
               Set_Field (Req, "parity", Parity.Get_Active_Text);
               Set_Field (Req, "stop", Float'Value (Stop.Get_Active_Text));
               Set_Field (Req, "inverted", Inv.Get_Active);
            end if;
         end;

      elsif Protocol = "i2c" then
         declare
            SCL : constant Gtk_Combo_Box_Text :=
              Channel_Choice (Int (Old, "scl", Near (1)));
         begin
            Add ("SDA", New_Label ("D" & Img (Ch)));
            Add ("SCL", SCL);
            Finish;
            if Ok then
               Set_Field (Req, "scl", Chosen (SCL));
               Set_Field (Req, "sda", Ch);
            end if;
         end;

      elsif Protocol = "spi" then
         declare
            Clk   : constant Gtk_Combo_Box_Text :=
              Channel_Choice (Int (Old, "clk", Near (1)));
            Edge  : constant Gtk_Combo_Box_Text :=
              Combo ("rising|falling", Str (Old, "edge", "rising"));
            Width : constant Gtk_Spin_Button := New_Spin (4.0, 32.0, 1.0, 0);
            MSB   : constant Gtk_Check_Button :=
              Check ("MSB first", Bool (Old, "msb_first", True));
            Role  : constant Gtk_Combo_Box_Text :=
              Combo ("MOSI|MISO", Str (Old, "role", "MOSI"));
            CS    : constant Gtk_Combo_Box_Text :=
              New_Combo ("none|D0|D1|D2|D3|D4|D5|D6|D7|D8|D9|D10|D11|D12"
                         & "|D13|D14|D15");
            CS_Active : constant Gtk_Combo_Box_Text :=
              Combo ("low|high", Str (Old, "cs_active", "low"));
         begin
            Width.Set_Value (Gdouble (Int (Old, "width", 8)));
            CS.Set_Active (Gint (Int (Old, "cs", -1) + 1));
            CS.Set_Tooltip_Text
              ("With a chip select, words start when it becomes active;"
               & " without, after a pause in the clock");
            Add ("Data", New_Label ("D" & Img (Ch)));
            Add ("Data line", Role);
            Add ("Clock", Clk);
            Add ("Chip select", CS);
            Add ("Chip select active", CS_Active);
            Add ("Data read on", Edge);
            Add ("Bits per word", Width);
            Add ("", MSB);
            Finish;
            if Ok then
               Set_Field (Req, "role", Role.Get_Active_Text);
               if CS.Get_Active > 0 then
                  Set_Field (Req, "cs", Integer (CS.Get_Active) - 1);
                  Set_Field (Req, "cs_active", CS_Active.Get_Active_Text);
               end if;
               Set_Field (Req, "clk", Chosen (Clk));
               Set_Field (Req, "data", Ch);
               Set_Field (Req, "edge", Edge.Get_Active_Text);
               Set_Field (Req, "width", Value (Width));
               Set_Field (Req, "msb_first", MSB.Get_Active);
            end if;
         end;

      elsif Protocol = "onewire" then
         Add ("Data", New_Label ("D" & Img (Ch)));
         Add ("", New_Label ("Standard speed: a low of up to 15 us is a 1"));
         Finish;
         if Ok then
            Set_Field (Req, "ch", Ch);
         end if;

      elsif Protocol = "can" then
         declare
            Rate : constant Gtk_Combo_Box_Text := Gtk_Combo_Box_Text_New_With_Entry;
         begin
            for R of Can_Rates loop
               Rate.Append_Text (R.all);
            end loop;
            Gtk_GEntry (Rate.Get_Child).Set_Text
              (Img (Int (Old, "bitrate", 500_000)));
            Add ("CAN RX or TX", New_Label ("D" & Img (Ch)));
            Add ("Bit rate", Rate);
            Finish;
            if Ok then
               Set_Field (Req, "ch", Ch);
               Set_Field (Req, "bitrate",
                          Integer'Value (Gtk_GEntry (Rate.Get_Child).Get_Text));
            end if;
         end;

      elsif Protocol = "ws2812" then
         declare
            Order : constant Gtk_Combo_Box_Text :=
              Combo ("grb|rgb", Str (Old, "order", "grb"));
         begin
            Add ("Data", New_Label ("D" & Img (Ch)));
            Add ("Colour order", Order);
            Finish;
            if Ok then
               Set_Field (Req, "ch", Ch);
               Set_Field (Req, "order", Order.Get_Active_Text);
            end if;
         end;

      else   --  i2s
         declare
            BCLK  : constant Gtk_Combo_Box_Text :=
              Channel_Choice (Int (Old, "bclk", Near (2)));
            WS    : constant Gtk_Combo_Box_Text :=
              Channel_Choice (Int (Old, "ws", Near (1)));
            Fmt   : constant Gtk_Combo_Box_Text :=
              Combo ("i2s|left", Str (Old, "format", "i2s"));
            Width : constant Gtk_Spin_Button := New_Spin (4.0, 32.0, 1.0, 0);
         begin
            Width.Set_Value (Gdouble (Int (Old, "width", 16)));
            Add ("Data", New_Label ("D" & Img (Ch)));
            Add ("Bit clock", BCLK);
            Add ("Word select", WS);
            Add ("Bits per sample", Width);
            Add ("Format", Fmt);
            Finish;
            if Ok then
               Set_Field (Req, "bclk", Chosen (BCLK));
               Set_Field (Req, "ws", Chosen (WS));
               Set_Field (Req, "data", Ch);
               Set_Field (Req, "width", Value (Width));
               Set_Field (Req, "format", Fmt.Get_Active_Text);
            end if;
         end;
      end if;

      Dialog.Destroy;
      return (if Ok then Req else JSON_Null);
   exception
      when Constraint_Error =>
         Dialog.Destroy;
         Report ("Not a number: the rate must be a whole number");
         return JSON_Null;
   end Ask;

   -- -------------------------------------------------------------------------
   --  The label menu
   -- -------------------------------------------------------------------------

   Menu         : Gtk_Menu;
   Menu_Channel : Channel := 0;

   Trigger_Names : constant array (1 .. 5) of access constant String :=
     (new String'("No trigger"), new String'("Trigger on rising edge"),
      new String'("Trigger on falling edge"), new String'("Trigger while high"),
      new String'("Trigger while low"));
   Trigger_Letters : constant String (1 .. 5) := " rfhl";
   Stop_Names : constant array (1 .. 5) of access constant String :=
     (new String'("Do not stop on this channel"),
      new String'("Stop on rising edge"), new String'("Stop on falling edge"),
      new String'("Stop when high"), new String'("Stop when low"));

   Protocols : constant array (1 .. 7) of access constant String :=
     (new String'("uart"), new String'("i2c"), new String'("spi"),
      new String'("i2s"), new String'("onewire"), new String'("can"),
      new String'("ws2812"));

   Trigger_Items  : array (Trigger_Letters'Range) of Gtk_Menu_Item;
   Stop_Items     : array (Trigger_Letters'Range) of Gtk_Menu_Item;
   Protocol_Items : array (Protocols'Range) of Gtk_Menu_Item;
   Remove_Item    : Gtk_Menu_Item;
   Rename_Item    : Gtk_Menu_Item;

   --  Ask for a channel's name; empty gives it back its D0 .. D15
   procedure Rename (Ch : Channel) is
      Dialog : Gtk_Dialog;
      Name   : Gtk_GEntry;
      Grid   : constant Gtk_Grid := Row_Grid;
      Ignore : Gtk_Widget;
   begin
      Gtk_New (Dialog, "Name of D" & Img (Ch), Parent,
               Modal or Destroy_With_Parent);
      Gtk_New (Name);
      Name.Set_Text (Wave_View.Channel_Name (Ch));
      Name.Set_Activates_Default (True);
      Name.Set_Max_Length (12);
      Grid.Attach (New_Label ("Name"), 0, 0);
      Grid.Attach (Name, 1, 0);
      Grid.Set_Column_Spacing (12);
      Grid.Set_Border_Width (12);
      Dialog.Get_Content_Area.Pack_Start (Grid);
      Ignore := Dialog.Add_Button ("Cancel", Gtk_Response_Cancel);
      Ignore := Dialog.Add_Button ("OK", Gtk_Response_OK);
      Dialog.Set_Default_Response (Gtk_Response_OK);
      Dialog.Show_All;
      if Dialog.Run = Gtk_Response_OK then
         Wave_View.Set_Channel_Name (Ch, Name.Get_Text);
         Fill_List;
      end if;
      Dialog.Destroy;
   end Rename;

   Match_Item, No_Match_Item : Gtk_Menu_Item;

   --  Ask what to find in channel Ch's decoded data
   procedure Ask_Match (Ch : Channel) is
      Dialog : Gtk_Dialog;
      Text   : Gtk_GEntry;
      Mode   : constant Gtk_Combo_Box_Text :=
        Combo ("text|hex values", (if Match_Hex and then Ch = Match_Ch
                                   then "hex values" else "text"));
      Grid   : constant Gtk_Grid := Row_Grid;
      Ignore : Gtk_Widget;
   begin
      Gtk_New (Dialog, "Trigger on D" & Img (Ch) & "'s decoded data", Parent,
               Modal or Destroy_With_Parent);
      Gtk_New (Text);
      Text.Set_Text (if Ch = Match_Ch then To_String (Match_Text) else "");
      Text.Set_Activates_Default (True);
      Text.Set_Tooltip_Text
        ("What the decoder must find, one after the other: text (Hello), "
         & "or hex values (48 65 6C, 0x123)");
      Grid.Attach (New_Label ("Find"), 0, 0);
      Grid.Attach (Text, 1, 0);
      Grid.Attach (New_Label ("as"), 0, 1);
      Grid.Attach (Mode, 1, 1);
      Grid.Attach (New_Label ("The capture streams until it is found"), 0, 2, 2, 1);
      Grid.Set_Column_Spacing (12);
      Grid.Set_Row_Spacing (6);
      Grid.Set_Border_Width (12);
      Dialog.Get_Content_Area.Pack_Start (Grid);
      Ignore := Dialog.Add_Button ("Cancel", Gtk_Response_Cancel);
      Ignore := Dialog.Add_Button ("OK", Gtk_Response_OK);
      Dialog.Set_Default_Response (Gtk_Response_OK);
      Dialog.Show_All;
      if Dialog.Run = Gtk_Response_OK and then Text.Get_Text /= "" then
         Match_Ch := Ch;
         Match_Text := To_Unbounded_String (Text.Get_Text);
         Match_Hex := Mode.Get_Active_Text = "hex values";
         if Length (Match_Values) = 0 then
            Report ("Not hex values: " & Text.Get_Text);
            Match_Ch := -1;
         end if;
         Show_Match;
         Wave_View.Changed_Setup;
      end if;
      Dialog.Destroy;
   end Ask_Match;

   procedure On_Item (Self : access Gtk_Menu_Item_Record'Class) is
      Item : constant Gtk_Menu_Item := Gtk_Menu_Item (Self);
      Ch   : constant Channel := Menu_Channel;
   begin
      for T in Trigger_Items'Range loop
         if Item = Trigger_Items (T) then
            Wave_View.Set_Channel_Trigger (Ch, Trigger_Letters (T));
            return;
         end if;
         if Item = Stop_Items (T) then
            Wave_View.Set_Channel_Stop (Ch, Trigger_Letters (T));
            return;
         end if;
      end loop;
      for P in Protocol_Items'Range loop
         if Item = Protocol_Items (P) then
            declare
               Req : constant JSON_Value := Ask (Ch, Protocols (P).all);
            begin
               if Kind (Req) = JSON_Object_Type then
                  Requests (Ch) := Req;
                  Results (Ch) := JSON_Null;
                  Wave_View.Set_Tag (Ch, Tag (Req));
                  Run (Ch);
               end if;
            end;
            return;
         end if;
      end loop;
      if Item = Match_Item then
         Ask_Match (Ch);
      elsif Item = No_Match_Item then
         Match_Ch := -1;
         Show_Match;
         Wave_View.Changed_Setup;
      elsif Item = Remove_Item then
         Remove (Ch);
      elsif Item = Rename_Item then
         Rename (Ch);
      end if;
   end On_Item;

   procedure Show_Menu (Ch : Natural; Button : Guint; Time : Guint32) is
      Current : constant String := Str (Requests (Ch), "protocol", "");

      function New_Item (Label : String) return Gtk_Menu_Item is
         Item : Gtk_Menu_Item;
      begin
         Gtk_New (Item, Label);
         Item.On_Activate (On_Item'Access);
         Menu.Append (Item);
         return Item;
      end New_Item;

      procedure Separator is
         S : Gtk.Separator_Menu_Item.Gtk_Separator_Menu_Item;
      begin
         Gtk.Separator_Menu_Item.Gtk_New (S);
         Menu.Append (S);
      end Separator;
   begin
      if Menu /= null then
         Menu.Destroy;
      end if;
      Menu_Channel := Ch;
      Gtk_New (Menu);

      --  The current choices are marked with a bullet
      for T in Trigger_Items'Range loop
         Trigger_Items (T) := New_Item
           ((if Wave_View.Channel_Trigger (Ch) = Trigger_Letters (T)
             then "● " else "    ") & Trigger_Names (T).all);
      end loop;

      --  The stop condition, in a submenu
      declare
         Sub  : Gtk_Menu;
         Head : Gtk_Menu_Item;
      begin
         Gtk_New (Sub);
         for T in Stop_Items'Range loop
            Gtk_New (Stop_Items (T),
                     (if Wave_View.Channel_Stop (Ch) = Trigger_Letters (T)
                      then "● " else "    ") & Stop_Names (T).all);
            Stop_Items (T).On_Activate (On_Item'Access);
            Sub.Append (Stop_Items (T));
         end loop;
         Gtk_New (Head, (if Wave_View.Channel_Stop (Ch) /= ' ' then "● "
                         else "    ") & "Stop the capture");
         Head.Set_Submenu (Sub);
         Menu.Append (Head);
      end;
      Separator;
      Rename_Item := New_Item ("    Name ...");
      Separator;
      for P in Protocol_Items'Range loop
         Protocol_Items (P) := New_Item
           ((if Current = Protocols (P).all then "● " else "    ")
            & "Decode as " & Name (Protocols (P).all) & " ...");
      end loop;
      if Current /= "" then
         Separator;
         Remove_Item := New_Item ("    Remove the " & Name (Current)
                                  & " decoder");
      else
         Remove_Item := null;
      end if;
      Match_Item := null;
      No_Match_Item := null;
      if Current /= "" then
         Separator;
         Match_Item := New_Item
           ((if Match_Ch = Ch then "● " else "    ") & "Trigger on decoded data ...");
         if Match_Ch = Ch then
            No_Match_Item := New_Item ("    No trigger on decoded data");
         end if;
      end if;

      Menu.Show_All;
      Menu.Popup (Button => Button, Activate_Time => Time);
   end Show_Menu;

   procedure Set_Parent (Window : Gtk.Window.Gtk_Window) is
   begin
      Parent := Window;
   end Set_Parent;

   procedure On_Report (Handler : Report_Handler) is
   begin
      Reporter := Handler;
   end On_Report;

end Decoders;
