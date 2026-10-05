-- ***************************************************************************
--                      LogicBridge GUI - Segment Table Body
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

with Ada.Strings.Fixed;      use Ada.Strings.Fixed;
with Ada.Text_IO;

with Glib;                   use Glib;
with Gtk.Box;                use Gtk.Box;
with Gtk.Cell_Renderer_Text; use Gtk.Cell_Renderer_Text;
with Gtk.Enums;              use Gtk.Enums;
with Gtk.Label;              use Gtk.Label;
with Gtk.List_Store;         use Gtk.List_Store;
with Gtk.Scrolled_Window;    use Gtk.Scrolled_Window;
with Gtk.Tree_Model;         use Gtk.Tree_Model;
with Gtk.Tree_Selection;     use Gtk.Tree_Selection;
with Gtk.Tree_View;          use Gtk.Tree_View;
with Gtk.Tree_View_Column;   use Gtk.Tree_View_Column;
with Gtk.Widget;             use Gtk.Widget;

with Wave_View;

package body Segment_Table is

   Col_Number : constant := 0;
   Col_Time   : constant := 1;
   Col_Length : constant := 2;
   Col_Gap    : constant := 3;
   Col_Index  : constant := 4;     --  hidden: the segment

   Max_Rows   : constant := 20_000;

   Box     : Gtk_Vbox;
   Title   : Gtk_Label;
   Store   : Gtk_List_Store;
   List    : Gtk_Tree_View;
   Filling : Boolean := False;

   function Img (N : Integer) return String is
     (Trim (N'Image, Ada.Strings.Left));

   procedure On_Select (Self : access Gtk_Tree_Selection_Record'Class) is
      Model : Gtk_Tree_Model;
      Iter  : Gtk_Tree_Iter;
   begin
      if Filling then
         return;
      end if;
      Self.Get_Selected (Model, Iter);
      if Iter /= Null_Iter then
         Wave_View.Show_Segment (Positive (Get_Int (Model, Iter, Col_Index)));
      end if;
   end On_Select;

   function Create return Gtk_Widget is
      Scroll : Gtk_Scrolled_Window;
      Titles : constant array (Col_Number .. Col_Gap) of String (1 .. 10) :=
        ("#         ", "Start     ", "Length    ", "Gap before");
      Dummy  : Gint;
   begin
      Gtk_New_Vbox (Box, Spacing => 2);
      Gtk_New (Title, "");
      Title.Set_Halign (Align_Start);
      Box.Pack_Start (Title, Expand => False, Padding => 4);
      Gtk_New (Store, (Col_Number .. Col_Gap => GType_String,
                       Col_Index => GType_Int));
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
      Scroll.Set_Size_Request (420, 170);
      Scroll.Add (List);
      Box.Pack_Start (Scroll, Expand => True, Fill => True);
      return Gtk_Widget (Box);
   end Create;

   procedure Refresh is
      N : constant Natural := Wave_View.Segment_Count;
   begin
      Filling := True;
      Store.Clear;
      for K in 1 .. Natural'Min (N, Max_Rows) loop
         declare
            S    : constant Wave_View.Segment_Info := Wave_View.Segment (K);
            Iter : Gtk_Tree_Iter;
         begin
            Store.Append (Iter);
            Store.Set (Iter, Col_Number, Img (K));
            Store.Set (Iter, Col_Time, Wave_View.Time_Text (S.Time));
            Store.Set (Iter, Col_Length,
                       (if S.Length >= 0.0 then Wave_View.Time_Text (S.Length)
                        else "(cut off)"));
            Store.Set (Iter, Col_Gap,
                       (if S.Gap >= 0.0 then Wave_View.Time_Text (S.Gap) else ""));
            Store.Set (Iter, Col_Index, Gint (K));
         end;
      end loop;
      Filling := False;
      Title.Set_Text
        (Img (N) & " segments"
         & (if N > Max_Rows then "; the first" & Max_Rows'Image & " listed" else "")
         & ".  Choose one to see it.");
      if N > 0 then
         Box.Show_All;
      else
         Box.Hide;
      end if;
   end Refresh;

   procedure Save_CSV (File_Name : String) is
      use Ada.Text_IO;
      F : File_Type;

      package LF_IO is new Ada.Text_IO.Float_IO (Long_Float);

      --  Seconds as plain decimals, to the nanosecond
      function Seconds (X : Long_Float) return String is
         Image : String (1 .. 40);
      begin
         LF_IO.Put (Image, X, Aft => 9, Exp => 0);
         return Trim (Image, Ada.Strings.Left);
      end Seconds;

      function Num (X : Long_Float) return String is
        (if X < 0.0 then "" else Seconds (X));
   begin
      Create (F, Out_File, File_Name);
      Put_Line (F, "segment,first_sample,last_sample,start_sample,stop_sample,"
                & "start_s,length_s,gap_s");
      for K in 1 .. Wave_View.Segment_Count loop
         declare
            S : constant Wave_View.Segment_Info := Wave_View.Segment (K);
         begin
            Put_Line (F, Img (K) & "," & Img (S.First) & "," & Img (S.Last - 1)
                      & "," & Img (S.Start) & ","
                      & (if S.Stop >= 0 then Img (S.Stop) else "") & ","
                      & Seconds (S.Time) & ","
                      & Num (S.Length) & "," & Num (S.Gap));
         end;
      end loop;
      Close (F);
   end Save_CSV;

end Segment_Table;
