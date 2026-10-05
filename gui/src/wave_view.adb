-- ***************************************************************************
--                      LogicBridge GUI - Waveform View Body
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

with Ada.Containers.Vectors;
with Ada.Numerics.Long_Elementary_Functions;
with Ada.Strings.Fixed;      use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;  use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Cairo;                  use Cairo;
with Cairo.Image_Surface;
with Cairo.Png;
with Gdk.Event;              use Gdk.Event;
with Gdk.Types;              use Gdk.Types;
with Gdk.Types.Keysyms;      use Gdk.Types.Keysyms;
with Gtk.Widget;             use Gtk.Widget;

with Gui_Client;
with Units;                  use Units;

package body Wave_View is

   use type Gtk.Drawing_Area.Gtk_Drawing_Area;

   Area : Gtk.Drawing_Area.Gtk_Drawing_Area;

   subtype Channel is Natural range 0 .. 15;

   -- -------------------------------------------------------------------------
   --  Layout and colours
   -- -------------------------------------------------------------------------

   Label_Width : constant Gdouble := 142.0;
   Overview_H  : constant Gdouble := 18.0;   --  the whole capture, on top
   Ruler_H     : constant Gdouble := 26.0;
   Top         : constant Gdouble := Overview_H + Ruler_H;
   Footer      : constant Gdouble := 24.0;
   Side        : constant Gdouble := 8.0;
   Max_Row     : constant Gdouble := 64.0;   --  a row is not taller

   type Colour is record
      R, G, B : Gdouble;
   end record;

   --  The resistor colour code, as on the analyzer's probe wires
   Wire_Colour : constant array (Channel) of Colour :=
     ((0.55, 0.55, 0.55),   --  black shows as grey on black
      (0.60, 0.40, 0.20),   --  brown
      (0.90, 0.20, 0.20),   --  red
      (1.00, 0.60, 0.10),   --  orange
      (0.95, 0.90, 0.20),   --  yellow
      (0.30, 0.85, 0.30),   --  green
      (0.35, 0.55, 1.00),   --  blue
      (0.75, 0.45, 0.95),   --  violet
      (0.70, 0.70, 0.70),   --  grey
      (0.95, 0.95, 0.95),   --  white
      (0.55, 0.55, 0.55), (0.60, 0.40, 0.20), (0.90, 0.20, 0.20),
      (1.00, 0.60, 0.10), (0.95, 0.90, 0.20), (0.30, 0.85, 0.30));

   Background : constant Colour := (0.07, 0.07, 0.09);
   Row_Shade  : constant Colour := (0.10, 0.10, 0.13);
   Grid       : constant Colour := (0.22, 0.22, 0.26);
   Text_C     : constant Colour := (0.85, 0.85, 0.85);
   Dim_C      : constant Colour := (0.40, 0.40, 0.45);
   Trigger_C  : constant Colour := (1.00, 0.35, 0.35);
   Stop_C     : constant Colour := (1.00, 0.65, 0.20);
   Box_C      : constant Colour := (0.40, 0.65, 1.00);
   Pulse_C    : constant Colour := (1.00, 1.00, 1.00);
   Cursor_C   : constant array (1 .. 2) of Colour :=
     ((0.30, 0.90, 0.95), (0.95, 0.55, 0.95));

   procedure Set (Cr : Cairo_Context; C : Colour; Alpha : Gdouble := 1.0) is
   begin
      Set_Source_Rgba (Cr, C.R, C.G, C.B, Alpha);
   end Set;

   procedure Text (Cr : Cairo_Context; X, Y : Gdouble; S : String;
                   C : Colour) is
   begin
      Set (Cr, C);
      Move_To (Cr, X, Y);
      Show_Text (Cr, S);
   end Text;

   function Text_Width (S : String) return Gdouble is
     (7.2 * Gdouble (S'Length));

   function Img (N : Integer) return String is
     (Trim (N'Image, Ada.Strings.Left));

   -- -------------------------------------------------------------------------
   --  State
   -- -------------------------------------------------------------------------

   type Trigger_Condition is (None, Rising, Falling, High, Low);
   Trigger_Letter : constant array (Trigger_Condition) of Character :=
     (None => ' ', Rising => 'r', Falling => 'f', High => 'h', Low => 'l');

   Enabled_Mask : Unsigned_16 := 16#00FF#;
   type Condition_Array is array (Channel) of Trigger_Condition;
   Triggers     : Condition_Array := (others => None);
   Stops        : Condition_Array := (others => None);   --  stop on these
   Tags         : array (Channel) of Unbounded_String;
   Matches      : array (Channel) of Unbounded_String;   --  decoded triggers
   Names        : array (Channel) of Unbounded_String;
   Status       : Unbounded_String;
   Menu_Handler : Label_Menu_Handler;

   --  The rows: the channels shown, in order, and each channel's row
   Show_All  : Boolean := False;
   Rows      : array (0 .. 15) of Channel := (others => 0);
   Row_Count : Positive := 16;
   Row_Of    : array (Channel) of Integer := (others => -1);

   --  The capture
   Cap_Id       : Integer := -1;
   Cap_Count    : Natural := 0;
   Cap_Rate     : Long_Float := 1.0;
   Cap_Channels : Unsigned_16 := 0;
   Cap_Trigger  : Integer := -1;
   Cap_Stop     : Integer := -1;

   --  The view: samples V_First .. V_First + V_Span
   V_First : Long_Float := 0.0;
   V_Span  : Long_Float := 1.0;

   --  A "view" reply: columns over samples First .. Last of capture Id
   type Column is record
      Any_High, All_High : Unsigned_16;
   end record;
   package Column_Vectors is new Ada.Containers.Vectors (Natural, Column);

   type View_Data is record
      Columns : Column_Vectors.Vector;
      First   : Natural := 0;
      Last    : Natural := 0;
      Id      : Integer := -2;
   end record;

   Shown : View_Data;   --  of the view
   Whole : View_Data;   --  of the whole capture, for the overview

   In_Flight : Boolean := False;   --  a "view" request is out
   Wanted    : Boolean := False;   --  the view changed since

   --  The mouse
   type Drag_Kind is (No_Drag, Pan, Move_Cursor, Select_Range, Move_View);
   Drag       : Drag_Kind := No_Drag;
   Drag_X     : Gdouble := 0.0;      --  where it started
   Drag_Now   : Gdouble := 0.0;      --  where it is
   Drag_First : Long_Float := 0.0;
   Drag_Which : Positive := 1;       --  the cursor moved
   Moved      : Boolean := False;
   Hover_X    : Gdouble := -1.0;
   Hover_Ch   : Integer := -1;

   --  Cursors, as sample positions; -1 = not placed
   Cursors : array (1 .. 2) of Long_Float := (-1.0, -1.0);

   --  The pulse under the pointer
   Pulse_Ch     : Integer := -1;
   Pulse_First  : Natural := 0;
   Pulse_Last   : Natural := 0;
   Pulse_Text   : Unbounded_String;
   Pulse_Out    : Boolean := False;   --  a request is out
   Pulse_Wanted : Boolean := False;   --  the pointer moved since
   Want_Ch      : Channel := 0;
   Want_At      : Natural := 0;

   --  Measurement of the hovered channel across the view
   Measured    : Unbounded_String;
   Measure_Key : Unbounded_String;   --  what the measurement is of

   --  Decoded items
   type Decoded_Item is record
      First, Last : Natural;
      Ch          : Channel;
      Label       : Unbounded_String;
      Mark        : Boolean;   --  start or stop: a marker, not a box
      Error       : Boolean;
      Lit         : Boolean := False;   --  a WS2812 LED: in its colour
      Light       : Colour := (0.0, 0.0, 0.0);
   end record;
   package Item_Vectors is new Ada.Containers.Vectors (Positive, Decoded_Item);
   Decoded : Item_Vectors.Vector;

   Change_Callback : Change_Handler;
   Segments_Callback : Change_Handler;
   Run_Callback    : Change_Handler;

   procedure Redraw is
   begin
      if Area /= null then
         Area.Queue_Draw;
      end if;
   end Redraw;

   procedure Changed is
   begin
      if Change_Callback /= null then
         Change_Callback.all;
      end if;
   end Changed;

   function Captured (Ch : Integer) return Boolean is
     (Ch in Channel and then Cap_Count > 0
      and then (Cap_Channels and Shift_Left (1, Ch)) /= 0);

   --  Which channels have rows: those on, captured, decoded or triggering,
   --  or all of them
   procedure Update_Rows is
      N : Natural := 0;
   begin
      Row_Of := (others => -1);
      for Ch in Channel loop
         if Show_All
           or else ((Enabled_Mask or Cap_Channels) and Shift_Left (1, Ch)) /= 0
           or else Length (Tags (Ch)) > 0
           or else Triggers (Ch) /= None
           or else Stops (Ch) /= None
         then
            Rows (N) := Ch;
            Row_Of (Ch) := N;
            N := N + 1;
         end if;
      end loop;
      if N = 0 then
         for Ch in Channel loop
            Rows (Ch) := Ch;
            Row_Of (Ch) := Ch;
         end loop;
         N := 16;
      end if;
      Row_Count := N;
   end Update_Rows;

   -- -------------------------------------------------------------------------
   --  Geometry
   -- -------------------------------------------------------------------------

   --  The waveform area
   procedure Geometry (L, T, W, H : out Gdouble) is
   begin
      L := Label_Width;
      T := Top;
      W := Gdouble'Max (1.0, Gdouble (Area.Get_Allocated_Width)
                                  - Label_Width - Side);
      H := Gdouble'Max (1.0, Gdouble (Area.Get_Allocated_Height)
                                  - Top - Footer);
   end Geometry;

   function Row_Height return Gdouble is
      L, T, W, H : Gdouble;
   begin
      Geometry (L, T, W, H);
      return Gdouble'Min (Max_Row, H / Gdouble (Row_Count));
   end Row_Height;

   function Row_Y (Ch : Channel) return Gdouble is
     (Top + Row_Height * Gdouble (Row_Of (Ch)));

   function Sample_X (S : Long_Float) return Gdouble is
      L, T, W, H : Gdouble;
   begin
      Geometry (L, T, W, H);
      return L + W * Gdouble ((S - V_First) / V_Span);
   end Sample_X;

   function X_Sample (X : Gdouble) return Long_Float is
      L, T, W, H : Gdouble;
   begin
      Geometry (L, T, W, H);
      return V_First + V_Span * Long_Float ((X - L) / W);
   end X_Sample;

   function Channel_At (Y : Gdouble) return Integer is
      Row : constant Integer :=
        Integer (Gdouble'Floor ((Y - Top) / Row_Height));
   begin
      return (if Y >= Top and then Row in 0 .. Row_Count - 1 then Rows (Row)
              else -1);
   end Channel_At;

   --  A gated capture's segments: where each starts in the capture, and
   --  its time then (seconds from the first start); none otherwise
   type Seg is record
      First : Natural;
      T     : Long_Float;
      Start : Natural := 0;     --  where the start and stop conditions were
      Stop  : Integer := -1;
   end record;
   package Seg_Vectors is new Ada.Containers.Vectors (Positive, Seg);
   Segs : Seg_Vectors.Vector;

   --  The segment that holds sample position S, by halving; 0 if none
   function Seg_At (S : Long_Float) return Natural is
      Lo : Positive := 1;
      Hi : Natural := Natural (Segs.Length);
   begin
      if Hi = 0 then
         return 0;
      end if;
      while Lo < Hi loop
         declare
            Mid : constant Positive := (Lo + Hi + 1) / 2;
         begin
            if Long_Float (Segs (Mid).First) <= S then
               Lo := Mid;
            else
               Hi := Mid - 1;
            end if;
         end;
      end loop;
      return Lo;
   end Seg_At;

   --  The first sample after segment K
   function Seg_End (K : Positive) return Natural is
     (if K < Natural (Segs.Length) then Segs (K + 1).First else Cap_Count);

   --  Seconds from the trigger (or from the start) to sample position S;
   --  across a gated capture's gaps, the real time
   function Time_At (S : Long_Float) return Long_Float is
      K : constant Natural := Seg_At (S);
   begin
      if K = 0 then
         return (S - Long_Float (Integer'Max (0, Cap_Trigger))) / Cap_Rate;
      end if;
      return Segs (K).T + (S - Long_Float (Segs (K).First)) / Cap_Rate;
   end Time_At;

   function Time_Of (Sample : Natural) return Long_Float is
     (Time_At (Long_Float (Sample)));

   function Time_Text (Seconds : Long_Float) return String is
      use Ada.Numerics.Long_Elementary_Functions;
      package LF_IO is new Ada.Text_IO.Float_IO (Long_Float);
      T     : constant Long_Float := Seconds;
      A     : constant Long_Float := abs T;
      Scale : constant Long_Float :=
        (if A >= 1.0 then 1.0 elsif A >= 1.0E-3 then 1.0E3
         elsif A >= 1.0E-6 then 1.0E6 else 1.0E9);
      Unit  : constant String :=
        (if A >= 1.0 then " s" elsif A >= 1.0E-3 then " ms"
         elsif A >= 1.0E-6 then " µs" else " ns");
      --  Decimals to tell one sample from the next
      Decimals : constant Natural := Natural'Max
        (0, Natural'Min (6, Integer (Long_Float'Ceiling
           (Log (Cap_Rate / Scale, 10.0)))));
      Image : String (1 .. 40);
   begin
      if A < 1.0E-12 then
         return "0 s";
      end if;
      LF_IO.Put (Image, T * Scale, Aft => Natural'Max (1, Decimals), Exp => 0);
      declare
         R : constant String := Trim (Image, Ada.Strings.Left);
      begin
         return (if Decimals = 0 then R (R'First .. R'Last - 2) else R) & Unit;
      end;
   end Time_Text;

   --  A ruler's label: with the decimals its steps need
   function Tick_Text (Seconds, Step : Long_Float) return String is
      use Ada.Numerics.Long_Elementary_Functions;
      package LF_IO is new Ada.Text_IO.Float_IO (Long_Float);
      A     : constant Long_Float := Long_Float'Max (abs Seconds, Step);
      Scale : constant Long_Float :=
        (if A >= 1.0 then 1.0 elsif A >= 1.0E-3 then 1.0E3
         elsif A >= 1.0E-6 then 1.0E6 else 1.0E9);
      Unit  : constant String :=
        (if A >= 1.0 then " s" elsif A >= 1.0E-3 then " ms"
         elsif A >= 1.0E-6 then " µs" else " ns");
      Decimals : constant Natural := Natural'Max
        (0, Natural'Min (9, Integer (Long_Float'Ceiling
           (-Log (Step * Scale, 10.0) - 1.0E-9))));
      Image : String (1 .. 40);
   begin
      if abs Seconds < Step / 1000.0 then
         return "0" & Unit;
      end if;
      LF_IO.Put (Image, Seconds * Scale, Aft => Natural'Max (1, Decimals),
                 Exp => 0);
      declare
         R : constant String := Trim (Image, Ada.Strings.Left);
      begin
         return (if Decimals = 0 then R (R'First .. R'Last - 2) else R) & Unit;
      end;
   end Tick_Text;

   -- -------------------------------------------------------------------------
   --  Fetching views
   -- -------------------------------------------------------------------------

   procedure Store (Into : in out View_Data; Reply : JSON_Value;
                    Payload : String) is
   begin
      Into.First := Get (Reply, "first");
      Into.Last  := Get (Reply, "last");
      Into.Id    := Get (Reply, "capture");
      Into.Columns.Clear;
      for J in 0 .. Payload'Length / 4 - 1 loop
         declare
            P : constant Natural := Payload'First + 4 * J;
            function B (I : Natural) return Unsigned_16 is
              (Unsigned_16 (Character'Pos (Payload (I))));
         begin
            Into.Columns.Append
              ((Any_High => B (P) or Shift_Left (B (P + 1), 8),
                All_High => B (P + 2) or Shift_Left (B (P + 3), 8)));
         end;
      end loop;
   end Store;

   procedure Request_View;

   procedure On_View (Reply : JSON_Value; Payload : String) is
   begin
      In_Flight := False;
      if Get (Reply, "ok") and then Integer'(Get (Reply, "capture")) = Cap_Id
      then
         Store (Shown, Reply, Payload);
         Redraw;
      end if;
      if Wanted then
         Request_View;
      end if;
   end On_View;

   procedure Request_View is
      L, T, W, H : Gdouble;
   begin
      if Cap_Count = 0 then
         return;
      end if;
      if In_Flight then
         Wanted := True;
         return;
      end if;
      Wanted := False;
      Geometry (L, T, W, H);
      declare
         First : constant Natural := Natural
           (Long_Float'Max (0.0, Long_Float'Floor (V_First)));
         Last  : constant Natural := Natural'Min
           (Cap_Count, Natural (Long_Float'Ceiling (V_First + V_Span)) + 1);
         Req   : constant JSON_Value := Create_Object;
      begin
         if First >= Last then
            return;
         end if;
         Set_Field (Req, "first", First);
         Set_Field (Req, "last", Last);
         Set_Field (Req, "width", Natural'Min (Last - First, Natural (W)));
         In_Flight := True;
         Gui_Client.Request ("view", Req, On_View'Access);
      end;
   end Request_View;

   procedure On_Overview (Reply : JSON_Value; Payload : String) is
   begin
      if Get (Reply, "ok") then
         Store (Whole, Reply, Payload);
         Redraw;
      end if;
   end On_Overview;

   procedure Request_Overview is
      L, T, W, H : Gdouble;
      Req : constant JSON_Value := Create_Object;
   begin
      if Cap_Count = 0 then
         return;
      end if;
      Geometry (L, T, W, H);
      Set_Field (Req, "width", Natural'Min (Cap_Count, Natural (W)));
      Gui_Client.Request ("view", Req, On_Overview'Access);
   end Request_Overview;

   --  Show V_Span samples from V_First, kept within the capture
   procedure Show_Samples (First, Span : Long_Float) is
      Total : constant Long_Float := Long_Float (Cap_Count);
   begin
      V_Span := Long_Float'Max (Long_Float'Min (8.0, Total),
                                Long_Float'Min (Span, Total));
      V_First := Long_Float'Max (0.0, Long_Float'Min (First, Total - V_Span));
      Request_View;
      Redraw;
      Changed;
   end Show_Samples;

   --  Show the same span around sample S
   procedure Centre_On (S : Long_Float) is
   begin
      Show_Samples (S - V_Span / 2.0, V_Span);
   end Centre_On;

   -- -------------------------------------------------------------------------
   --  Measuring: the hovered channel across the view, and the pulse
   --  under the pointer
   -- -------------------------------------------------------------------------

   function Num (Reply : JSON_Value; Name : String) return Float is
     (case Kind (Get (Reply, Name)) is
         when JSON_Int_Type   => Float (Integer'(Get (Reply, Name))),
         when JSON_Float_Type => Float (Get_Long_Float (Reply, Name)),
         when others          => -1.0);

   procedure On_Measure (Reply : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
      Result : Unbounded_String;
   begin
      if not Get (Reply, "ok") then
         return;
      end if;
      if Num (Reply, "freq") > 0.0 then
         Append (Result, Eng (Num (Reply, "freq"), "Hz") & " on average, ");
      end if;
      Append (Result, Img (Get (Reply, "rising")) & " rising edges, high "
              & Img (Integer (Num (Reply, "duty"))) & " %");
      Measured := Result;
      Redraw;
   end On_Measure;

   --  Measure the hovered channel if the view or the channel changed
   procedure Update_Measurement is
      First, Last : Natural;
   begin
      if not Captured (Hover_Ch) then
         Measured := Null_Unbounded_String;
         Measure_Key := Null_Unbounded_String;
         return;
      end if;
      View_Range (First, Last);
      declare
         Key : constant String :=
           Hover_Ch'Image & First'Image & Last'Image & Cap_Id'Image;
         Req : constant JSON_Value := Create_Object;
      begin
         if Key = To_String (Measure_Key) then
            return;
         end if;
         Measure_Key := To_Unbounded_String (Key);
         Measured := Null_Unbounded_String;
         Set_Field (Req, "ch", Hover_Ch);
         Set_Field (Req, "first", First);
         Set_Field (Req, "last", Last);
         Gui_Client.Request ("measure", Req, On_Measure'Access);
      end;
   end Update_Measurement;

   procedure Send_Pulse_Request;

   procedure On_Pulse (Reply : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
      Result : Unbounded_String;
   begin
      Pulse_Out := False;
      if Get (Reply, "ok") and then Hover_Ch >= 0 then
         Pulse_Ch    := Get (Reply, "ch");
         Pulse_First := Get (Reply, "first");
         Pulse_Last  := Get (Reply, "last");
         Append (Result, Channel_Label (Pulse_Ch)
                 & (if Integer'(Get (Reply, "level")) = 1 then " high "
                    else " low "));
         if Num (Reply, "width") > 0.0 then
            Append (Result, Eng (Num (Reply, "width"), "s"));
         else
            Append (Result, (if Segs.Is_Empty then "(to the capture's edge)"
                             else "(to the segment's edge)"));
         end if;
         if Num (Reply, "period") > 0.0 then
            Append (Result, ", period " & Eng (Num (Reply, "period"), "s")
                    & " (" & Eng (Num (Reply, "freq"), "Hz") & "), high "
                    & Img (Integer (Num (Reply, "duty"))) & " %");
         end if;
         Pulse_Text := Result;
         Redraw;
      end if;
      if Pulse_Wanted then
         Send_Pulse_Request;
      end if;
   end On_Pulse;

   procedure Send_Pulse_Request is
      Req : constant JSON_Value := Create_Object;
   begin
      Pulse_Wanted := False;
      Pulse_Out := True;
      Set_Field (Req, "ch", Want_Ch);
      Set_Field (Req, "at", Want_At);
      Gui_Client.Request ("pulse", Req, On_Pulse'Access);
   end Send_Pulse_Request;

   --  The pulse under the pointer, asked for unless it is the one known
   procedure Update_Pulse is
      S : Natural;
   begin
      if not Captured (Hover_Ch) or else Hover_X < 0.0 then
         Pulse_Ch := -1;
         return;
      end if;
      S := Natural (Long_Float'Max (0.0, Long_Float'Min
             (Long_Float (Cap_Count - 1), Long_Float'Floor (X_Sample (Hover_X)))));
      if Pulse_Ch = Hover_Ch and then S in Pulse_First .. Pulse_Last - 1 then
         return;
      end if;
      Want_Ch := Hover_Ch;
      Want_At := S;
      if Pulse_Out then
         Pulse_Wanted := True;
      else
         Send_Pulse_Request;
      end if;
   end Update_Pulse;

   -- -------------------------------------------------------------------------
   --  Cursors on edges
   -- -------------------------------------------------------------------------

   Snap_Which : Positive := 1;

   --  Move the cursor to the edge next to it, if one is within a few
   --  pixels
   procedure On_Snap (Reply : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
      Reach : constant Gdouble := 8.0;
      Here  : constant Gdouble := Sample_X (Cursors (Snap_Which));
      Best  : Gdouble := Reach;
      type Edge_Pair is array (1 .. 2) of Integer;
   begin
      if not Get (Reply, "ok") or else Cursors (Snap_Which) < 0.0 then
         return;
      end if;
      for Edge of Edge_Pair'(Get (Reply, "first"), Get (Reply, "last")) loop
         if Edge in 1 .. Cap_Count - 1
           and then abs (Sample_X (Long_Float (Edge)) - Here) <= Best
         then
            Best := abs (Sample_X (Long_Float (Edge)) - Here);
            Cursors (Snap_Which) := Long_Float (Edge);
         end if;
      end loop;
      Redraw;
      Changed;
   end On_Snap;

   procedure Snap (Which : Positive; Ch : Integer) is
      Req : constant JSON_Value := Create_Object;
   begin
      if Captured (Ch) and then Cursors (Which) >= 0.0 then
         Snap_Which := Which;
         Set_Field (Req, "ch", Ch);
         Set_Field (Req, "at", Natural (Long_Float'Min
                      (Long_Float (Cap_Count - 1), Cursors (Which))));
         Gui_Client.Request ("pulse", Req, On_Snap'Access);
      end if;
   end Snap;

   --  Cursor A to the channel's next or previous edge
   procedure On_Edge (Reply : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
   begin
      if Get (Reply, "ok")
        and then Kind (Get (Reply, "sample")) = JSON_Int_Type
      then
         Cursors (1) := Long_Float (Integer'(Get (Reply, "sample")));
         if Cursors (1) < V_First or else Cursors (1) > V_First + V_Span then
            Centre_On (Cursors (1));
         end if;
         Redraw;
         Changed;
      end if;
   end On_Edge;

   procedure To_Edge (Direction : String) is
      Req : constant JSON_Value := Create_Object;
   begin
      if not Captured (Hover_Ch) then
         return;
      end if;
      Set_Field (Req, "ch", Hover_Ch);
      Set_Field (Req, "from", Natural (Long_Float'Max (0.0,
                   (if Cursors (1) >= 0.0 then Cursors (1)
                    else X_Sample (Hover_X)))));
      Set_Field (Req, "dir", Direction);
      Gui_Client.Request ("edge", Req, On_Edge'Access);
   end To_Edge;

   -- -------------------------------------------------------------------------
   --  Drawing
   -- -------------------------------------------------------------------------

   --  A 1-2-5 step giving about Count divisions over Span seconds
   function Nice_Step (Span : Long_Float; Count : Positive) return Long_Float
   is
      use Ada.Numerics.Long_Elementary_Functions;
      Raw    : constant Long_Float := Span / Long_Float (Count);
      Decade : constant Long_Float :=
        10.0 ** Long_Float'Floor (Log (Raw, 10.0));
      type Steps is array (1 .. 4) of Long_Float;
   begin
      for M of Steps'(1.0, 2.0, 5.0, 10.0) loop
         if M * Decade >= Raw then
            return M * Decade;
         end if;
      end loop;
      return 10.0 * Decade;
   end Nice_Step;

   procedure Draw_Ruler (Cr : Cairo_Context; L, T, W, H : Gdouble) is
      Span : constant Long_Float := V_Span / Cap_Rate;
      Step : constant Long_Float :=
        Nice_Step (Span, Positive'Max (2, Integer (W / 110.0)));
      Label_End : Gdouble := L - 100.0;   --  where the last label ended

      --  The ticks of samples A .. B, which have no gap in them
      procedure Ticks (A, B : Long_Float) is
         T0 : constant Long_Float := Time_At (A);
         T1 : constant Long_Float := T0 + (B - A) / Cap_Rate;
         K  : Long_Float := Long_Float'Ceiling (T0 / Step);
      begin
         while K * Step <= T1 loop
            declare
               X : constant Gdouble := Gdouble'Floor
                 (Sample_X (A + (K * Step - T0) * Cap_Rate)) + 0.5;
               S : constant String := Tick_Text (K * Step, Step);
               X_Text : constant Gdouble := Gdouble'Max (L, Gdouble'Min
                 (L + W - Text_Width (S), X - Text_Width (S) / 2.0));
            begin
               Set (Cr, Grid);
               Move_To (Cr, X, T);
               Line_To (Cr, X, T + H);
               Stroke (Cr);
               if X_Text > Label_End + 8.0 then
                  Text (Cr, X_Text, T - 8.0, S, Dim_C);
                  Label_End := X_Text + Text_Width (S);
               end if;
            end;
            K := K + 1.0;
         end loop;
      end Ticks;

      A : Long_Float := V_First;
      Last : constant Long_Float := V_First + V_Span;
   begin
      Set_Line_Width (Cr, 1.0);
      --  Segment by segment
      while A < Last loop
         declare
            K : constant Natural := Seg_At (A);
            B : constant Long_Float :=
              (if K = 0 then Last
               else Long_Float'Min (Last, Long_Float (Seg_End (K))));
         begin
            Ticks (A, B);
            exit when B <= A;
            A := B;
         end;
      end loop;
   end Draw_Ruler;

   --  The joins between a gated capture's segments: a break in every
   --  row, and over it the time left out
   procedure Draw_Joins (Cr : Cairo_Context; T, H : Gdouble) is
      Last_X : Gdouble := -1000.0;
      K      : Natural := Seg_At (V_First);
   begin
      if K = 0 then
         return;
      end if;
      K := K + 1;
      while K <= Natural (Segs.Length)
        and then Long_Float (Segs (K).First) <= V_First + V_Span
      loop
         declare
            X   : constant Gdouble := Gdouble'Floor
              (Sample_X (Long_Float (Segs (K).First))) + 0.5;
            Gap : constant Float := Float
              (Segs (K).T - (Segs (K - 1).T
                 + Long_Float (Segs (K).First - Segs (K - 1).First) / Cap_Rate));
         begin
            if X - Last_X >= 6.0 then
               Set (Cr, Background);
               Rectangle (Cr, X - 2.0, T, 4.0, H);
               Fill (Cr);
               Set (Cr, Dim_C);
               Set_Line_Width (Cr, 1.0);
               Move_To (Cr, X - 2.0, T);
               Line_To (Cr, X - 2.0, T + H);
               Move_To (Cr, X + 2.0, T);
               Line_To (Cr, X + 2.0, T + H);
               Stroke (Cr);
               declare
                  S : constant String := "+" & Eng (Gap, "s");
               begin
                  if X - Last_X > Text_Width (S) + 16.0 then
                     Set (Cr, Background, 0.85);
                     Rectangle (Cr, X + 3.0, T + 1.0, Text_Width (S) + 4.0, 14.0);
                     Fill (Cr);
                     Text (Cr, X + 5.0, T + 12.0, S, Text_C);
                  end if;
               end;
               Last_X := X;
            end if;
         end;
         K := K + 1;
      end loop;
   end Draw_Joins;

   --  The whole capture in a strip: where anything changes, and the view
   procedure Draw_Overview (Cr : Cairo_Context; L, W : Gdouble) is
      N : constant Natural := Natural (Whole.Columns.Length);
   begin
      Set (Cr, Row_Shade);
      Rectangle (Cr, L, 2.0, W, Overview_H - 4.0);
      Fill (Cr);
      if N > 0 and then Whole.Id = Cap_Id then
         Set (Cr, Dim_C);
         Set_Line_Width (Cr, 1.0);
         for J in 0 .. N - 1 loop
            if ((Whole.Columns (J).Any_High and not Whole.Columns (J).All_High)
                and Cap_Channels) /= 0
            then
               declare
                  X : constant Gdouble :=
                    Gdouble'Floor (L + W * Gdouble (J) / Gdouble (N)) + 0.5;
               begin
                  Move_To (Cr, X, 5.0);
                  Line_To (Cr, X, Overview_H - 5.0);
               end;
            end if;
         end loop;
         Stroke (Cr);
      end if;
      declare
         Total : constant Long_Float := Long_Float (Cap_Count);
         X0 : constant Gdouble := L + W * Gdouble (V_First / Total);
         X1 : constant Gdouble := L + W * Gdouble ((V_First + V_Span) / Total);
      begin
         Set (Cr, Box_C, 0.30);
         Rectangle (Cr, X0, 2.0, Gdouble'Max (2.0, X1 - X0), Overview_H - 4.0);
         Fill (Cr);
         Set (Cr, Box_C);
         Set_Line_Width (Cr, 1.0);
         Rectangle (Cr, Gdouble'Floor (X0) + 0.5, 2.5,
                    Gdouble'Max (2.0, Gdouble'Floor (X1 - X0)), Overview_H - 5.0);
         Stroke (Cr);
      end;
   end Draw_Overview;

   --  A condition as a small symbol: an edge, or a level
   procedure Symbol (Cr : Cairo_Context; C : Trigger_Condition;
                     X0, Y : Gdouble; Colour_Of : Colour) is
      Y0 : constant Gdouble := Y + 5.0;   --  low
      Y1 : constant Gdouble := Y - 5.0;   --  high
   begin
      if C = None then
         return;
      end if;
      Set (Cr, Colour_Of);
      Set_Line_Width (Cr, 1.5);
      case C is
         when Rising =>
            Move_To (Cr, X0, Y0); Line_To (Cr, X0 + 8.0, Y0);
            Line_To (Cr, X0 + 8.0, Y1); Line_To (Cr, X0 + 16.0, Y1);
         when Falling =>
            Move_To (Cr, X0, Y1); Line_To (Cr, X0 + 8.0, Y1);
            Line_To (Cr, X0 + 8.0, Y0); Line_To (Cr, X0 + 16.0, Y0);
         when High =>
            Move_To (Cr, X0, Y1); Line_To (Cr, X0 + 16.0, Y1);
         when Low =>
            Move_To (Cr, X0, Y0); Line_To (Cr, X0 + 16.0, Y0);
         when None =>
            null;
      end case;
      Stroke (Cr);
   end Symbol;

   procedure Draw_Labels (Cr : Cairo_Context; Width : Gdouble) is
      RH : constant Gdouble := Row_Height;
   begin
      for Row in 0 .. Row_Count - 1 loop
         declare
            Ch : constant Channel := Rows (Row);
            Y  : constant Gdouble := Top + RH * Gdouble (Row);
            On : constant Boolean := (Enabled_Mask and Shift_Left (1, Ch)) /= 0;
            Name : constant String := Channel_Label (Ch);
            Name_W : constant Gdouble := Text_Width (Name);
         begin
            if Row mod 2 = 0 then
               Set (Cr, Row_Shade);
               Rectangle (Cr, 0.0, Y, Width, RH);
               Fill (Cr);
            end if;
            Set (Cr, (if On then Wire_Colour (Ch) else Dim_C));
            Rectangle (Cr, 6.0, Y + RH / 2.0 - 5.0, 10.0, 10.0);
            if On then
               Fill (Cr);
            else
               Set_Line_Width (Cr, 1.0);
               Stroke (Cr);
            end if;
            Text (Cr, 22.0, Y + RH / 2.0 + 4.0, Name,
                  (if On then Text_C else Dim_C));
            if Length (Tags (Ch)) > 0 then
               Set_Font_Size (Cr, 10.0);
               --  Beside the name, or under it if the name is long
               if 22.0 + Name_W + 6.0 + 6.0 * Gdouble (Length (Tags (Ch)))
                 <= Label_Width - (if Stops (Ch) /= None then 50.0 else 30.0)
               then
                  Text (Cr, 22.0 + Name_W + 6.0, Y + RH / 2.0 + 4.0,
                        To_String (Tags (Ch)), Box_C);
               elsif RH >= 28.0 then
                  Text (Cr, 22.0, Y + RH / 2.0 + 15.0, To_String (Tags (Ch)),
                        Box_C);
               end if;
               Set_Font_Size (Cr, 12.0);
            end if;

            --  The trigger condition as a small symbol, and left of it
            --  the stop condition
            Symbol (Cr, Triggers (Ch), Label_Width - 26.0, Y + RH / 2.0,
                    Trigger_C);
            Symbol (Cr, Stops (Ch), Label_Width - 46.0, Y + RH / 2.0, Stop_C);

            --  A trigger on decoded data: what it waits for, in red, under
            --  the name (or in place of the symbols, in small rows)
            if Length (Matches (Ch)) > 0 then
               declare
                  M : constant String := "=" & To_String (Matches (Ch));
                  Shown : constant String :=
                    (if M'Length > 10 then M (M'First .. M'First + 8) & "~" else M);
               begin
                  Set_Font_Size (Cr, 10.0);
                  Text (Cr, Label_Width - 8.0 - Text_Width (Shown),
                        (if RH >= 44.0 then Y + RH / 2.0 + 17.0
                         else Y + RH / 2.0 + 4.0),
                        Shown, Trigger_C);
                  Set_Font_Size (Cr, 12.0);
               end;
            end if;
         end;
      end loop;
   end Draw_Labels;

   procedure Draw_Waves (Cr : Cairo_Context; L, W : Gdouble) is
      RH   : constant Gdouble := Row_Height;
      N    : constant Natural := Natural (Shown.Columns.Length);
      Span : constant Long_Float := Long_Float (Shown.Last - Shown.First);
   begin
      if N = 0 or else Shown.Id /= Cap_Id then
         return;
      end if;
      Set_Line_Width (Cr, 1.0);
      for Ch in Channel loop
         if Captured (Ch) and then Row_Of (Ch) >= 0 then
            declare
               Bit    : constant Unsigned_16 := Shift_Left (1, Ch);
               Y_High : constant Gdouble :=
                 Gdouble'Floor (Row_Y (Ch) + RH * 0.2) + 0.5;
               Y_Low  : constant Gdouble :=
                 Gdouble'Floor (Row_Y (Ch) + RH * 0.8) + 0.5;
               Prev   : Integer := -1;   --  0 low, 1 high, 2 changing
            begin
               Set (Cr, Wire_Colour (Ch));
               for J in 0 .. N - 1 loop
                  declare
                     C  : constant Column := Shown.Columns (J);
                     S0 : constant Long_Float :=
                       Long_Float (Shown.First) + Long_Float (J) * Span
                         / Long_Float (N);
                     S1 : constant Long_Float :=
                       Long_Float (Shown.First) + Long_Float (J + 1) * Span
                         / Long_Float (N);
                     X0 : constant Gdouble :=
                       Gdouble'Max (L, Gdouble'Min (L + W, Sample_X (S0)));
                     X1 : constant Gdouble :=
                       Gdouble'Max (L, Gdouble'Min (L + W, Sample_X (S1)));
                     State : constant Integer :=
                       (if (C.All_High and Bit) /= 0 then 1
                        elsif (C.Any_High and Bit) = 0 then 0 else 2);
                  begin
                     if X1 > X0 or else State /= Prev then
                        if State = 2 then
                           Rectangle (Cr, X0, Y_High,
                                      Gdouble'Max (1.0, X1 - X0),
                                      Y_Low - Y_High);
                           Fill (Cr);
                        else
                           declare
                              Y : constant Gdouble :=
                                (if State = 1 then Y_High else Y_Low);
                           begin
                              if Prev in 0 .. 1 and then Prev /= State then
                                 Move_To (Cr, X0, Y_High);
                                 Line_To (Cr, X0, Y_Low);
                              end if;
                              Move_To (Cr, X0, Y);
                              Line_To (Cr, X1, Y);
                              Stroke (Cr);
                           end;
                        end if;
                        Prev := State;
                     end if;
                  end;
               end loop;
            end;
         end if;
      end loop;
   end Draw_Waves;

   procedure Draw_Decoded (Cr : Cairo_Context; L, W : Gdouble) is
      RH : constant Gdouble := Row_Height;
   begin
      for It of Decoded loop
         if Row_Of (It.Ch) >= 0 then
            declare
               X0 : constant Gdouble := Sample_X (Long_Float (It.First));
               X1 : constant Gdouble := Sample_X (Long_Float (It.Last + 1));
               Y  : constant Gdouble := Row_Y (It.Ch);
               S  : constant String := To_String (It.Label);
            begin
               if X1 >= L and then X0 <= L + W then
                  if It.Mark then
                     Set (Cr, (0.95, 0.95, 0.4));
                     Arc (Cr, X0, Y + RH / 2.0, 3.5, 0.0, 6.2832);
                     Fill (Cr);
                     if RH >= 14.0 then
                        Text (Cr, X0 + 5.0, Y + 11.0, S, (0.95, 0.95, 0.4));
                     end if;
                  else
                     declare
                        C : constant Colour :=
                          (if It.Error then (0.95, 0.30, 0.30) else Box_C);
                        BX : constant Gdouble := X0 + 1.0;
                        BW : constant Gdouble :=
                          Gdouble'Max (1.0, X1 - X0 - 2.0);
                     begin
                        --  See-through, so the waveform shows under it; an
                        --  LED in its own colour
                        if It.Lit then
                           Set (Cr, It.Light, 0.75);
                        else
                           Set (Cr, C, 0.25);
                        end if;
                        Rectangle (Cr, BX, Y + 2.0, BW, RH - 4.0);
                        Fill (Cr);
                        if BW > 3.0 then
                           Set (Cr, C, 0.9);
                           Set_Line_Width (Cr, 1.0);
                           Rectangle (Cr, Gdouble'Floor (BX) + 0.5,
                                      Gdouble'Floor (Y + 2.0) + 0.5,
                                      Gdouble'Floor (BW),
                                      Gdouble'Floor (RH - 5.0));
                           Stroke (Cr);
                        end if;
                     end;
                     if X1 - X0 >= Text_Width (S) + 4.0 and then RH >= 14.0
                     then
                        Text (Cr, (X0 + X1 - Text_Width (S)) / 2.0,
                              Y + RH / 2.0 + 4.0, S,
                              --  Dark on a bright LED
                              (if It.Lit and then 0.3 * It.Light.R
                                 + 0.6 * It.Light.G + 0.1 * It.Light.B > 0.5
                               then (0.0, 0.0, 0.0) else (1.0, 1.0, 1.0)));
                     end if;
                  end if;
               end if;
            end;
         end if;
      end loop;
   end Draw_Decoded;

   --  A bracket over the pulse under the pointer
   procedure Draw_Pulse (Cr : Cairo_Context; L, W : Gdouble) is
   begin
      if Pulse_Ch in Channel and then Pulse_Ch = Hover_Ch
        and then Row_Of (Pulse_Ch) >= 0
      then
         declare
            X0 : constant Gdouble := Gdouble'Max
              (L, Sample_X (Long_Float (Pulse_First)));
            X1 : constant Gdouble := Gdouble'Min
              (L + W, Sample_X (Long_Float (Pulse_Last)));
            Y  : constant Gdouble :=
              Gdouble'Floor (Row_Y (Pulse_Ch) + Row_Height * 0.1) + 0.5;
         begin
            if X1 > X0 then
               Set (Cr, Pulse_C, 0.8);
               Set_Line_Width (Cr, 1.0);
               Move_To (Cr, X0 + 0.5, Y + 4.0);
               Line_To (Cr, X0 + 0.5, Y);
               Line_To (Cr, X1 - 0.5, Y);
               Line_To (Cr, X1 - 0.5, Y + 4.0);
               Stroke (Cr);
            end if;
         end;
      end if;
   end Draw_Pulse;

   procedure Draw_Marker (Cr : Cairo_Context; S : Long_Float; C : Colour;
                          Name : String; T, H : Gdouble) is
      X : constant Gdouble := Gdouble'Floor (Sample_X (S)) + 0.5;
   begin
      Set (Cr, C);
      Set_Line_Width (Cr, 1.0);
      Set_Dash (Cr, (4.0, 3.0), 0.0);
      Move_To (Cr, X, T);
      Line_To (Cr, X, T + H);
      Stroke (Cr);
      Set_Dash (Cr, (1 .. 0 => 0.0), 0.0);
      Text (Cr, X + 3.0, T + 12.0, Name, C);
   end Draw_Marker;

   function Footer_Text return String is
      Result : Unbounded_String;
   begin
      if Cap_Count = 0 then
         return "No capture yet.  Click a channel label to turn it on "
           & "or off, right-click it for its trigger, decoder and name; "
           & """All channels"" shows the others.";
      end if;
      if Cursors (1) >= 0.0 then
         Append (Result, "A " & Time_Text (Time_At (Cursors (1))) & "  ");
      end if;
      if Cursors (2) >= 0.0 then
         Append (Result, "B " & Time_Text (Time_At (Cursors (2))) & "  ");
      end if;
      if Cursors (1) >= 0.0 and then Cursors (2) >= 0.0
        and then Cursors (1) /= Cursors (2)
      then
         declare
            D : constant Long_Float :=
              abs (Time_At (Cursors (2)) - Time_At (Cursors (1)));
         begin
            Append (Result, "B-A " & Time_Text (D) & " (" & Eng (Float (1.0 / D), "Hz")
                    & ")   ");
         end;
      end if;
      if Pulse_Ch >= 0 and then Pulse_Ch = Hover_Ch then
         Append (Result, Pulse_Text);
         if Length (Measured) > 0 then
            Append (Result, "   in view: " & To_String (Measured));
         end if;
      elsif Hover_X >= 0.0 then
         Append (Result, "t = " & Time_Text (Time_At (X_Sample (Hover_X))));
      elsif Length (Result) = 0 then
         Append (Result, "Wheel zooms, drag pans, right drag zooms to a "
                 & "range, right click shows all; click sets cursor A, "
                 & "shift-click B");
      end if;
      return To_String (Result);
   end Footer_Text;

   procedure Draw (Cr : Cairo_Context) is
      L, T, W, H : Gdouble;
      RH : Gdouble;
   begin
      Geometry (L, T, W, H);
      RH := Row_Height;
      Set (Cr, Background);
      Paint (Cr);
      Select_Font_Face (Cr, "Monospace", Cairo_Font_Slant_Normal,
                        Cairo_Font_Weight_Normal);
      Set_Font_Size (Cr, 12.0);

      Draw_Labels (Cr, L + W);

      if Cap_Count > 0 then
         Draw_Overview (Cr, L, W);
         Save (Cr);
         Rectangle (Cr, L, Overview_H, W, Ruler_H + RH * Gdouble (Row_Count));
         Clip (Cr);
         Draw_Ruler (Cr, L, T, W, RH * Gdouble (Row_Count));
         Draw_Waves (Cr, L, W);
         Draw_Decoded (Cr, L, W);
         Draw_Joins (Cr, T, RH * Gdouble (Row_Count));
         Draw_Pulse (Cr, L, W);
         if Cap_Trigger >= 0 then
            Draw_Marker (Cr, Long_Float (Cap_Trigger), Trigger_C, "T", T,
                         RH * Gdouble (Row_Count));
         end if;
         if Cap_Stop >= 0 then
            Draw_Marker (Cr, Long_Float (Cap_Stop), Stop_C, "Stop", T,
                         RH * Gdouble (Row_Count));
         end if;
         for C in Cursors'Range loop
            if Cursors (C) >= 0.0 then
               Draw_Marker (Cr, Cursors (C), Cursor_C (C),
                            (if C = 1 then "A" else "B"), T,
                            RH * Gdouble (Row_Count));
            end if;
         end loop;
         if Drag = Select_Range and then Moved then
            Set (Cr, Box_C, 0.20);
            Rectangle (Cr, Gdouble'Min (Drag_X, Drag_Now), T,
                       abs (Drag_Now - Drag_X), RH * Gdouble (Row_Count));
            Fill (Cr);
         end if;
         Restore (Cr);
      end if;

      if Length (Status) > 0 then
         declare
            S : constant String := To_String (Status);
         begin
            Set (Cr, Background, 0.85);
            Rectangle (Cr, L + W - Text_Width (S) - 8.0, Overview_H + 2.0,
                       Text_Width (S) + 8.0, 18.0);
            Fill (Cr);
            Text (Cr, L + W - Text_Width (S) - 2.0, Overview_H + 15.0, S,
                  Trigger_C);
         end;
      end if;
      Text (Cr, 6.0, T + H + 17.0, Footer_Text, Text_C);
   end Draw;

   function On_Draw
     (Self : access Gtk_Widget_Record'Class;
      Cr   : Cairo_Context) return Boolean
   is
      pragma Unreferenced (Self);
   begin
      Draw (Cr);
      return True;
   end On_Draw;

   procedure Save_PNG (File_Name : String) is
      Surface : constant Cairo_Surface := Cairo.Image_Surface.Create
        (Cairo.Image_Surface.Cairo_Format_RGB24,
         Area.Get_Allocated_Width, Area.Get_Allocated_Height);
      Cr      : constant Cairo_Context := Create (Surface);
      Status  : Cairo_Status;
   begin
      Draw (Cr);
      Status := Cairo.Png.Write_To_Png (Surface, File_Name);
      Destroy (Cr);
      Surface_Destroy (Surface);
      if Status /= Cairo_Status_Success then
         raise Constraint_Error with "cannot write " & File_Name;
      end if;
   end Save_PNG;

   -- -------------------------------------------------------------------------
   --  Mouse and keys
   -- -------------------------------------------------------------------------

   procedure Zoom (Factor : Long_Float; At_X : Gdouble) is
      L, T, W, H : Gdouble;
   begin
      Geometry (L, T, W, H);
      declare
         Frac : constant Long_Float := Long_Float'Max
           (0.0, Long_Float'Min (1.0, Long_Float ((At_X - L) / W)));
         Anchor : constant Long_Float := V_First + Frac * V_Span;
         New_Span : constant Long_Float := V_Span * Factor;
      begin
         Show_Samples (Anchor - Frac * New_Span, New_Span);
         Update_Measurement;
         Update_Pulse;
      end;
   end Zoom;

   function On_Scroll
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Scroll) return Boolean
   is
      pragma Unreferenced (Self);
      Factor : Long_Float;
   begin
      if Cap_Count = 0 then
         return False;
      end if;
      case Event.Direction is
         when Scroll_Up   => Factor := 0.8;
         when Scroll_Down => Factor := 1.25;
         when Scroll_Smooth =>
            if Event.Delta_Y < 0.0 then
               Factor := 0.8;
            elsif Event.Delta_Y > 0.0 then
               Factor := 1.25;
            else
               return False;
            end if;
         when others => return False;
      end case;
      Zoom (Factor, Event.X);
      return True;
   end On_Scroll;

   --  The view centred where X is in the overview
   procedure Overview_To (X : Gdouble) is
      L, T, W, H : Gdouble;
   begin
      Geometry (L, T, W, H);
      Centre_On (Long_Float (Cap_Count) * Long_Float'Max
                   (0.0, Long_Float'Min (1.0, Long_Float ((X - L) / W))));
   end Overview_To;

   function On_Press
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Button) return Boolean
   is
      pragma Unreferenced (Self);
      Ch : constant Integer := Channel_At (Event.Y);
   begin
      Area.Grab_Focus;
      if Event.The_Type /= Button_Press then
         return False;
      end if;

      --  The labels
      if Event.X < Label_Width then
         if Ch >= 0 then
            if Event.Button = 1 then
               Enabled_Mask := Enabled_Mask xor Shift_Left (1, Ch);
               Update_Rows;
            elsif Event.Button = 3 and then Menu_Handler /= null then
               Menu_Handler (Ch, Event.Button, Event.Time);
            end if;
            Redraw;
            Changed;
         end if;
         return True;
      end if;

      if Cap_Count = 0 then
         return False;
      end if;
      Drag_X := Event.X;
      Drag_Now := Event.X;
      Moved := False;
      if Event.Y < Overview_H then
         Drag := Move_View;
         Overview_To (Event.X);
      elsif Event.Button = 1 then
         Drag := Pan;
         Drag_First := V_First;
         --  On or near a cursor line: that cursor is moved instead
         for C in Cursors'Range loop
            if Cursors (C) >= 0.0
              and then abs (Sample_X (Cursors (C)) - Event.X) <= 5.0
            then
               Drag := Move_Cursor;
               Drag_Which := C;
            end if;
         end loop;
      elsif Event.Button = 3 then
         Drag := Select_Range;
      end if;
      return True;
   end On_Press;

   function On_Release
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Button) return Boolean
   is
      pragma Unreferenced (Self);
      Was : constant Drag_Kind := Drag;
   begin
      Drag := No_Drag;
      case Was is
         when Pan =>
            if not Moved then
               --  A click: place a cursor
               declare
                  C : constant Positive :=
                    (if (Event.State and Shift_Mask) /= 0 then 2 else 1);
               begin
                  Cursors (C) := Long_Float'Max
                    (0.0, Long_Float'Min
                       (Long_Float (Cap_Count),
                        Long_Float'Rounding (X_Sample (Event.X))));
                  Snap (C, Channel_At (Event.Y));
                  Changed;
               end;
            else
               Update_Measurement;
            end if;
         when Move_Cursor =>
            Snap (Drag_Which, Channel_At (Event.Y));
            Changed;
         when Select_Range =>
            if Moved then
               Show_Samples
                 (X_Sample (Gdouble'Min (Drag_X, Event.X)),
                  abs (X_Sample (Event.X) - X_Sample (Drag_X)));
            else
               Show_Samples (0.0, Long_Float (Cap_Count));
            end if;
            Update_Measurement;
         when Move_View | No_Drag =>
            null;
      end case;
      Redraw;
      return True;
   end On_Release;

   function On_Motion
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Motion) return Boolean
   is
      pragma Unreferenced (Self);
      L, T, W, H : Gdouble;
   begin
      Geometry (L, T, W, H);
      Drag_Now := Event.X;
      if Drag /= No_Drag and then abs (Event.X - Drag_X) > 3.0 then
         Moved := True;
      end if;
      case Drag is
         when Pan =>
            if Moved then
               Show_Samples
                 (Drag_First + Long_Float ((Drag_X - Event.X) / W) * V_Span,
                  V_Span);
            end if;
            return True;
         when Move_Cursor =>
            Cursors (Drag_Which) := Long_Float'Max
              (0.0, Long_Float'Min (Long_Float (Cap_Count),
                                    Long_Float'Rounding (X_Sample (Event.X))));
            Redraw;
            return True;
         when Select_Range =>
            Redraw;
            return True;
         when Move_View =>
            Overview_To (Event.X);
            return True;
         when No_Drag =>
            null;
      end case;

      Hover_X := (if Event.X >= L and then Event.X <= L + W
                    and then Event.Y >= Top
                  then Event.X else -1.0);
      declare
         Ch : constant Integer :=
           (if Hover_X >= 0.0 then Channel_At (Event.Y) else -1);
      begin
         if Ch /= Hover_Ch then
            Hover_Ch := Ch;
            Update_Measurement;
         end if;
      end;
      Update_Pulse;
      Redraw;
      return True;
   end On_Motion;

   function On_Enter
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Crossing) return Boolean
   is
      pragma Unreferenced (Self, Event);
   begin
      Area.Grab_Focus;   --  so that the keys work where the pointer is
      return False;
   end On_Enter;

   function On_Leave
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Crossing) return Boolean
   is
      pragma Unreferenced (Self, Event);
   begin
      Hover_X := -1.0;
      Hover_Ch := -1;
      Pulse_Ch := -1;
      Redraw;
      return False;
   end On_Leave;

   function On_Configure
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Configure) return Boolean
   is
      pragma Unreferenced (Self, Event);
   begin
      Request_View;
      Request_Overview;
      return False;
   end On_Configure;

   function On_Key
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk_Event_Key) return Boolean
   is
      pragma Unreferenced (Self);
      L, T, W, H : Gdouble;
      Key : constant Gdk_Key_Type := Event.Keyval;

      function Is_Letter (C : Character) return Boolean is
        (Key = Gdk_Key_Type (Character'Pos (C))
         or else Key = Gdk_Key_Type (Character'Pos (C) - 32));
   begin
      if Key = GDK_space then
         if Run_Callback /= null then
            Run_Callback.all;
         end if;
         return True;
      elsif Cap_Count = 0 then
         return False;
      end if;
      Geometry (L, T, W, H);
      declare
         Centre : constant Gdouble :=
           (if Hover_X >= 0.0 then Hover_X else L + W / 2.0);
      begin
         if Key = GDK_Left then
            Show_Samples (V_First - V_Span * 0.2, V_Span);
         elsif Key = GDK_Right then
            Show_Samples (V_First + V_Span * 0.2, V_Span);
         elsif Key = GDK_Up or else Key = GDK_plus or else Key = GDK_KP_Add
           or else Key = GDK_equal
         then
            Zoom (0.5, Centre);
         elsif Key = GDK_Down or else Key = GDK_minus
           or else Key = GDK_KP_Subtract
         then
            Zoom (2.0, Centre);
         elsif Is_Letter ('f') then
            Show_Samples (0.0, Long_Float (Cap_Count));
         elsif Is_Letter ('t') then
            if Cap_Trigger >= 0 then
               Centre_On (Long_Float (Cap_Trigger));
            end if;
         elsif (Key = GDK_Page_Down or else Key = GDK_Page_Up)
           and then not Segs.Is_Empty
         then
            --  To the next or the previous segment
            declare
               Here : constant Natural := Seg_At (V_First + V_Span / 2.0);
               K    : constant Natural :=
                 (if Key = GDK_Page_Down
                  then Natural'Min (Natural (Segs.Length), Here + 1)
                  else Natural'Max (1, Here - 1));
               Size : constant Long_Float :=
                 Long_Float (Seg_End (K) - Segs (K).First);
            begin
               Show_Samples (Long_Float (Segs (K).First) - Size * 0.05,
                             Size * 1.1);
            end;
         elsif Key = GDK_Home then
            Show_Samples (0.0, V_Span);
         elsif Key = GDK_End then
            Show_Samples (Long_Float (Cap_Count), V_Span);
         elsif Is_Letter ('n') then
            To_Edge ("next");
         elsif Is_Letter ('p') then
            To_Edge ("previous");
         elsif Key = GDK_Escape then
            Cursors := (-1.0, -1.0);
            Redraw;
            Changed;
         else
            return False;
         end if;
      end;
      Update_Measurement;
      Update_Pulse;
      return True;
   end On_Key;

   -- -------------------------------------------------------------------------
   --  Interface
   -- -------------------------------------------------------------------------

   function Create return Gtk.Drawing_Area.Gtk_Drawing_Area is
   begin
      Gtk.Drawing_Area.Gtk_New (Area);
      Area.Set_Size_Request (800, 360);
      Area.Set_Can_Focus (True);
      Area.Add_Events (Scroll_Mask or Smooth_Scroll_Mask or Button_Press_Mask
                       or Button_Release_Mask or Pointer_Motion_Mask
                       or Leave_Notify_Mask or Enter_Notify_Mask
                       or Structure_Mask or Key_Press_Mask);
      Area.On_Draw (On_Draw'Access);
      Area.On_Scroll_Event (On_Scroll'Access);
      Area.On_Button_Press_Event (On_Press'Access);
      Area.On_Button_Release_Event (On_Release'Access);
      Area.On_Motion_Notify_Event (On_Motion'Access);
      Area.On_Enter_Notify_Event (On_Enter'Access);
      Area.On_Leave_Notify_Event (On_Leave'Access);
      Area.On_Configure_Event (On_Configure'Access);
      Area.On_Key_Press_Event (On_Key'Access);
      Update_Rows;
      return Area;
   end Create;

   --  The segments' payload: 24 bytes each (see the protocol)
   procedure On_Segments (Reply : JSON_Value; Payload : String) is
      function Bytes (At_Byte, N : Natural) return Unsigned_64 is
         V : Unsigned_64 := 0;
      begin
         for B in reverse 0 .. N - 1 loop
            V := Shift_Left (V, 8)
              or Unsigned_64 (Character'Pos (Payload (Payload'First + At_Byte + B)));
         end loop;
         return V;
      end Bytes;
   begin
      Segs.Clear;
      if Get (Reply, "ok") then
         for K in 0 .. Payload'Length / 24 - 1 loop
            declare
               Raw : constant Unsigned_64 := Bytes (24 * K + 16, 8);
               --  Two's complement, 64 bits
               At_Sample : constant Long_Float :=
                 (if Raw < 2**63 then Long_Float (Raw)
                  else -Long_Float (not Raw) - 1.0);
            begin
               Segs.Append ((First => Natural (Bytes (24 * K, 4)),
                             T     => At_Sample / Cap_Rate,
                             Start => Natural (Bytes (24 * K + 8, 4)),
                             Stop  => (if Bytes (24 * K + 12, 4) = 16#FFFF_FFFF#
                                       then -1
                                       else Integer (Bytes (24 * K + 12, 4)))));
            end;
         end loop;
      end if;
      Redraw;
      Changed;
      if Segments_Callback /= null then
         Segments_Callback.all;
      end if;
   end On_Segments;

   function Segment_Count return Natural is (Natural (Segs.Length));

   function Segment (K : Positive) return Segment_Info is
      G      : constant Seg := Segs (K);
      Result : Segment_Info;
   begin
      Result.First := G.First;
      Result.Last := Seg_End (K);
      Result.Start := G.Start;
      Result.Stop := G.Stop;
      Result.Time := Time_At (Long_Float (G.Start));
      Result.Length :=
        (if G.Stop >= 0 then Long_Float (G.Stop - G.Start) / Cap_Rate else -1.0);
      if K > 1 then
         declare
            P : constant Seg := Segs (K - 1);
            Was : constant Natural := (if P.Stop >= 0 then P.Stop else Seg_End (K - 1));
         begin
            Result.Gap := Result.Time - Time_At (Long_Float (Was));
         end;
      end if;
      return Result;
   end Segment;

   procedure Show_Segment (K : Positive) is
      Size : constant Long_Float := Long_Float (Seg_End (K) - Segs (K).First);
   begin
      Show_Samples (Long_Float (Segs (K).First) - Size * 0.05, Size * 1.1);
   end Show_Segment;

   procedure On_Segments_Changed (Handler : Change_Handler) is
   begin
      Segments_Callback := Handler;
   end On_Segments_Changed;

   procedure Set_Capture (Info : JSON_Value; Keep_View : Boolean := False) is
      --  The view before, from the trigger (or the start)
      Old_Count : constant Natural := Cap_Count;
      Old_Rate  : constant Long_Float := Cap_Rate;
      Old_Zero  : constant Long_Float :=
        Long_Float (Integer'Max (0, Cap_Trigger));
      Old_First : constant Long_Float := V_First - Old_Zero;
      Old_Span  : constant Long_Float := V_Span;
   begin
      Decoded.Clear;
      Shown.Columns.Clear;
      Whole.Columns.Clear;
      Cursors := (-1.0, -1.0);
      Measure_Key := Null_Unbounded_String;
      Pulse_Ch := -1;
      if Kind (Info) /= JSON_Object_Type then
         Cap_Count := 0;
         Cap_Channels := 0;
         Update_Rows;
         Redraw;
         return;
      end if;
      Cap_Id := Get (Info, "id");
      Cap_Count := Get (Info, "samples");
      Cap_Rate := Long_Float (Integer'(Get (Info, "rate")));
      Cap_Channels := Unsigned_16 (Integer'(Get (Info, "channels")));
      Cap_Trigger :=
        (if Kind (Get (Info, "trigger_sample")) = JSON_Int_Type
         then Get (Info, "trigger_sample") else -1);
      Segs.Clear;
      if Segments_Callback /= null then
         Segments_Callback.all;
      end if;
      if Has_Field (Info, "segments")
        and then Integer'(Get (Info, "segments")) > 0
      then
         Gui_Client.Request ("segments", Create_Object, On_Segments'Access);
      end if;
      Cap_Stop :=
        (if Has_Field (Info, "stop_sample")
           and then Kind (Get (Info, "stop_sample")) = JSON_Int_Type
         then Get (Info, "stop_sample") else -1);
      In_Flight := False;
      Update_Rows;
      Request_Overview;
      if Keep_View and then Old_Count = Cap_Count
        and then Old_Rate = Cap_Rate
      then
         Show_Samples
           (Old_First + Long_Float (Integer'Max (0, Cap_Trigger)), Old_Span);
      elsif Cap_Stop >= 0 then
         --  From the trigger to the stop, with a little before
         declare
            Zero : constant Long_Float := Long_Float (Integer'Max (0, Cap_Trigger));
            Span : constant Long_Float := Long_Float (Cap_Count) - Zero;
         begin
            Show_Samples (Zero - Span / 10.0, Span * 1.1);
         end;
      else
         Show_Samples (0.0, Long_Float (Cap_Count));
      end if;
   end Set_Capture;

   function Enabled return Unsigned_16 is (Enabled_Mask);

   procedure Set_Enabled (Mask : Unsigned_16) is
   begin
      Enabled_Mask := Mask;
      Update_Rows;
      Redraw;
   end Set_Enabled;

   procedure Show_All_Channels (On : Boolean) is
   begin
      Show_All := On;
      Update_Rows;
      Redraw;
   end Show_All_Channels;

   --  Conditions as the protocol's text ("0r,3h"), and back
   function Image (Conditions : Condition_Array) return String is
      Result : Unbounded_String;
   begin
      for Ch in Channel loop
         if Conditions (Ch) /= None then
            if Length (Result) > 0 then
               Append (Result, ",");
            end if;
            Append (Result, Img (Ch) & Trigger_Letter (Conditions (Ch)));
         end if;
      end loop;
      return To_String (Result);
   end Image;

   function Parse (Text : String) return Condition_Array is
      Result : Condition_Array := (others => None);
      First  : Natural := Text'First;
   begin
      while First <= Text'Last loop
         declare
            Comma : constant Natural := Index (Text (First .. Text'Last), ",");
            Last  : constant Natural :=
              (if Comma = 0 then Text'Last else Comma - 1);
            Ch    : constant Channel :=
              Channel'Value (Text (First .. Last - 1));
         begin
            for C in Trigger_Condition loop
               if Trigger_Letter (C) = Text (Last) then
                  Result (Ch) := C;
               end if;
            end loop;
            First := Last + 2;
         end;
      end loop;
      return Result;
   exception
      when Constraint_Error =>
         return (others => None);
   end Parse;

   --  Set channel Ch's condition among Conditions; an edge clears an edge
   --  on any other channel, as only one is allowed
   procedure Set_Condition
     (Conditions : in out Condition_Array; Ch : Natural; Letter : Character)
   is
   begin
      for C in Trigger_Condition loop
         if Trigger_Letter (C) = Letter then
            if C in Rising | Falling then
               for Other in Channel loop
                  if Conditions (Other) in Rising | Falling then
                     Conditions (Other) := None;
                  end if;
               end loop;
            end if;
            Conditions (Ch) := C;
         end if;
      end loop;
      Update_Rows;
      Redraw;
      Changed;
   end Set_Condition;

   function Trigger return String is (Image (Triggers));

   procedure Set_Trigger (Text : String) is
   begin
      Triggers := Parse (Text);
      Update_Rows;
      Redraw;
   end Set_Trigger;

   function Channel_Trigger (Ch : Natural) return Character is
     (Trigger_Letter (Triggers (Ch)));

   procedure Set_Channel_Trigger (Ch : Natural; Condition : Character) is
   begin
      Set_Condition (Triggers, Ch, Condition);
   end Set_Channel_Trigger;

   procedure Set_Match (Ch : Natural; Text : String) is
   begin
      Matches (Ch) := To_Unbounded_String (Text);
      Redraw;
   end Set_Match;

   procedure Changed_Setup is
   begin
      Changed;
   end Changed_Setup;

   function Stop_On return String is (Image (Stops));

   procedure Set_Stop_On (Text : String) is
   begin
      Stops := Parse (Text);
      Update_Rows;
      Redraw;
   end Set_Stop_On;

   function Channel_Stop (Ch : Natural) return Character is
     (Trigger_Letter (Stops (Ch)));

   procedure Set_Channel_Stop (Ch : Natural; Condition : Character) is
   begin
      Set_Condition (Stops, Ch, Condition);
   end Set_Channel_Stop;

   function Stop_Sample return Integer is (Cap_Stop);

   function Channel_Name (Ch : Natural) return String is
     (To_String (Names (Ch)));

   procedure Set_Channel_Name (Ch : Natural; Name : String) is
   begin
      Names (Ch) := To_Unbounded_String (Trim (Name, Ada.Strings.Both));
      Redraw;
      Changed;
   end Set_Channel_Name;

   function Channel_Label (Ch : Natural) return String is
     (if Length (Names (Ch)) > 0 then To_String (Names (Ch))
      else "D" & Img (Ch));

   procedure Set_Tag (Ch : Natural; Text : String) is
   begin
      Tags (Ch) := To_Unbounded_String (Text);
      Update_Rows;
      Redraw;
   end Set_Tag;

   procedure On_Label_Menu (Handler : Label_Menu_Handler) is
   begin
      Menu_Handler := Handler;
   end On_Label_Menu;

   procedure Set_Status (Text : String) is
   begin
      Status := To_Unbounded_String (Text);
      Redraw;
   end Set_Status;

   function Hex (V : Natural; Digits_Count : Positive := 2) return String is
      H : constant String := "0123456789ABCDEF";
      S : String (1 .. Digits_Count);
      X : Natural := V;
   begin
      for I in reverse S'Range loop
         S (I) := H (X mod 16 + 1);
         X := X / 16;
      end loop;
      return S;
   end Hex;

   procedure Set_Decoded (Items : JSON_Array; Format : String) is
   begin
      Decoded.Clear;
      for I in 1 .. Length (Items) loop
         declare
            It   : constant JSON_Value := Get (Items, I);
            K    : constant String := Get (It, "k");
            D    : Decoded_Item;
         begin
            D.First := Get (It, "s");
            D.Last  := Get (It, "e");
            D.Ch    := Get (It, "ch");
            D.Mark  := K = "start" or else K = "stop";
            D.Error := Has_Field (It, "err");
            if K = "start" then
               D.Label := To_Unbounded_String ("S");
            elsif K = "stop" then
               D.Label := To_Unbounded_String ("P");
            elsif K = "reset" then
               D.Label := To_Unbounded_String
                 ((if Has_Field (It, "ack") and then not Boolean'(Get (It, "ack"))
                   then "RESET, no device" else "RESET"));
            elsif K = "ack" then
               D.Label := To_Unbounded_String
                 ((if Boolean'(Get (It, "ack")) then "ACK" else "no ACK"));
               D.Error := not Boolean'(Get (It, "ack"));
            elsif K = "id" or else K = "dlc" or else K = "crc" then
               declare
                  V : constant Natural := Get (It, "v");
               begin
                  D.Label := To_Unbounded_String
                    ((if K = "id" then "ID " & Hex (V, (if V > 16#7FF# then 8 else 3))
                      elsif K = "dlc" then "DLC" & V'Image
                      else "CRC " & Hex (V, 4))
                     & (if K = "id" and then Boolean'(Get (It, "rtr"))
                        then " RTR" else ""));
               end;
            elsif K = "led" then
               declare
                  V : constant Natural := Get (It, "v");
               begin
                  D.Label := To_Unbounded_String ("#" & Hex (V, 6));
                  D.Lit := True;
                  D.Light := (Gdouble (V / 65536) / 255.0,
                              Gdouble ((V / 256) mod 256) / 255.0,
                              Gdouble (V mod 256) / 255.0);
               end;
            else
               declare
                  V : constant Natural := Get (It, "v");
                  S : constant String :=
                    (if Format = "dec" then Img (V)
                     elsif Format = "ascii" and then V in 32 .. 126
                     then "'" & Character'Val (V) & "'"
                     elsif Format = "ascii" and then V = 10 then "\n"
                     elsif Format = "ascii" and then V = 13 then "\r"
                     else Hex (V, (if V > 255 then 4 else 2)));
               begin
                  if K = "address" then
                     D.Label := To_Unbounded_String
                       ((if Has_Field (It, "rw")
                            and then String'(Get (It, "rw")) = "r"
                         then "R " else "W ") & Hex (V));
                  elsif Has_Field (It, "lr") then
                     D.Label := To_Unbounded_String
                       ((if String'(Get (It, "lr")) = "l" then "L " else "R ")
                        & S);
                  else
                     D.Label := To_Unbounded_String (S);
                  end if;
                  if Has_Field (It, "ack") and then not Boolean'(Get (It, "ack"))
                  then
                     Append (D.Label, " NAK");
                  end if;
               end;
            end if;
            Decoded.Append (D);
         end;
      end loop;
      Redraw;
   end Set_Decoded;

   procedure Clear_Decoded is
   begin
      Decoded.Clear;
      Redraw;
   end Clear_Decoded;

   procedure Zoom_To (First, Last : Natural) is
      Span : constant Long_Float := Long_Float (Last - First) * 12.0 + 16.0;
   begin
      Cursors (1) := Long_Float (First);
      Show_Samples (Long_Float (First + Last) / 2.0 - Span / 2.0, Span);
   end Zoom_To;

   procedure Show_Range (First, Last : Integer) is
   begin
      Show_Samples (Long_Float (First), Long_Float (Last - First));
   end Show_Range;

   function Trigger_Sample return Integer is (Cap_Trigger);

   procedure View_Range (First, Last : out Natural) is
   begin
      First := Natural (Long_Float'Max (0.0, Long_Float'Floor (V_First)));
      Last  := Natural'Min
        (Cap_Count, Natural (Long_Float'Ceiling (V_First + V_Span)));
      if Last <= First then
         Last := Natural'Min (Cap_Count, First + 1);
      end if;
   end View_Range;

   procedure On_Change (Handler : Change_Handler) is
   begin
      Change_Callback := Handler;
   end On_Change;

   procedure On_Run (Handler : Change_Handler) is
   begin
      Run_Callback := Handler;
   end On_Run;

end Wave_View;
