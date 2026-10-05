-- ***************************************************************************
--                      LogicBridge GUI - About Box Body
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

with Ada.Calendar;                     use Ada.Calendar;
with Ada.Numerics.Elementary_Functions; use Ada.Numerics.Elementary_Functions;

with Cairo;                            use Cairo;
with Glib;                             use Glib;
with Glib.Main;
with Gtk.Box;                          use Gtk.Box;
with Gtk.Dialog;                       use Gtk.Dialog;
with Gtk.Drawing_Area;                 use Gtk.Drawing_Area;
with Gtk.Label;                        use Gtk.Label;
with Gtk.Widget;                       use Gtk.Widget;

with Server;

package body About_Box is

   --  What the UART line says, over and over, with a pause between
   Message    : constant String := "LogicBridge";
   Frame_Bits : constant := 10;                        --  start, 8 data, stop
   Pause_Bits : constant := 14;
   Round_Bits : constant := Message'Length * Frame_Bits + Pause_Bits;

   Bit_Width  : constant := 9.0;     --  pixels
   Speed      : constant := 11.0;    --  bits a second, flowing to the left
   Decode_At  : constant := 0.74;    --  the decoder's line, across the screen

   type Colour is record
      R, G, B : Gdouble;
   end record;

   --  The probe wires' colours, as in the display
   Yellow : constant Colour := (0.95, 0.90, 0.20);
   Green  : constant Colour := (0.30, 0.85, 0.30);
   Blue   : constant Colour := (0.35, 0.55, 1.00);
   Violet : constant Colour := (0.75, 0.45, 0.95);
   Box    : constant Colour := (0.40, 0.65, 1.00);
   Red    : constant Colour := (1.00, 0.35, 0.35);
   Dim    : constant Colour := (0.45, 0.45, 0.50);

   Screen  : Gtk_Drawing_Area;
   Started : Time;

   --  The UART line during bit N: idle high, and for each character a
   --  low start bit, its eight bits from the lowest, a high stop bit
   function UART (N : Integer) return Boolean is
      B : constant Natural := N mod Round_Bits;
   begin
      if B >= Message'Length * Frame_Bits then
         return True;
      end if;
      declare
         C : constant Natural :=
           Character'Pos (Message (Message'First + B / Frame_Bits));
         K : constant Natural := B mod Frame_Bits;
      begin
         return (case K is
                    when 0      => False,
                    when 9      => True,
                    when others => (C / 2 ** (K - 1)) mod 2 = 1);
      end;
   end UART;

   --  The clock: a period a bit (two steps a bit)
   function Clock_Line (N : Integer) return Boolean is (N mod 2 = 1);

   --  Low while a message is sent
   function Frame (N : Integer) return Boolean is
     (N mod Round_Bits >= Message'Length * Frame_Bits);

   --  A pulse every four bits (eight steps a bit), its width drifting
   function PWM (N : Integer) return Boolean is
      Period : constant := 32;
      Duty   : constant Float :=
        0.5 + 0.38 * Sin (Float (N / Period) * 0.37);
   begin
      return Float (N mod Period) < Duty * Float (Period);
   end PWM;

   function On_Draw
     (Self : access Gtk_Widget_Record'Class;
      Cr   : Cairo_Context) return Boolean
   is
      W   : constant Gdouble := Gdouble (Self.Get_Allocated_Width);
      H   : constant Gdouble := Gdouble (Self.Get_Allocated_Height);
      T   : constant Float := Float (Clock - Started);
      --  The bit at the screen's left edge; the first round starts just
      --  off the right edge, so that the flow comes in
      Pos : constant Float := Speed * T - Float (W) / Bit_Width;
      Row : constant Gdouble := H / 5.0;
      X_Decode : constant Gdouble := Gdouble'Floor (W * Decode_At) + 0.5;

      function X_Of (Bit : Float) return Gdouble is
        (Gdouble ((Bit - Pos) * Bit_Width));

      procedure Set (C : Colour; Alpha : Gdouble := 1.0) is
      begin
         Set_Source_Rgba (Cr, C.R, C.G, C.B, Alpha);
      end Set;

      --  A line of Steps steps a bit, in row R, with a glow: wide and
      --  faint under narrow and bright
      procedure Wave
        (R     : Natural;
         Steps : Positive;
         Level : not null access function (N : Integer) return Boolean;
         C     : Colour;
         Name  : String)
      is
         Y_High : constant Gdouble := Row * Gdouble (R) + Row * 0.25;
         Y_Low  : constant Gdouble := Row * Gdouble (R) + Row * 0.75;
         First  : constant Integer :=
           Integer (Float'Floor (Pos * Float (Steps))) - 1;
         Last   : constant Integer :=
           First + Integer (Float (W) / Bit_Width * Float (Steps)) + 3;
         Was    : Boolean := Level (First);
      begin
         Move_To (Cr, X_Of (Float (First) / Float (Steps)),
                  (if Was then Y_High else Y_Low));
         for N in First + 1 .. Last loop
            declare
               X   : constant Gdouble := X_Of (Float (N) / Float (Steps));
               Now : constant Boolean := Level (N);
            begin
               Line_To (Cr, X, (if Was then Y_High else Y_Low));
               if Now /= Was then
                  Line_To (Cr, X, (if Now then Y_High else Y_Low));
               end if;
               Was := Now;
            end;
         end loop;
         Set (C, 0.12);
         Set_Line_Width (Cr, 6.0);
         Stroke_Preserve (Cr);
         Set (C, 0.25);
         Set_Line_Width (Cr, 3.0);
         Stroke_Preserve (Cr);
         Set (C);
         Set_Line_Width (Cr, 1.3);
         Stroke (Cr);

         --  The row's name, on a patch of the background
         Set_Source_Rgba (Cr, 0.07, 0.07, 0.09, 0.8);
         Rectangle (Cr, 0.0, Y_High - 3.0, 8.0 + 7.0 * Gdouble (Name'Length),
                    14.0);
         Fill (Cr);
         Set (C);
         Move_To (Cr, 4.0, Y_High + 8.0);
         Show_Text (Cr, Name);
      end Wave;

      Round_First : constant Integer :=
        Integer (Float'Floor (Pos / Float (Round_Bits))) - 1;
   begin
      Set_Source_Rgb (Cr, 0.07, 0.07, 0.09);
      Paint (Cr);
      Select_Font_Face (Cr, "Monospace", Cairo_Font_Slant_Normal,
                        Cairo_Font_Weight_Normal);
      Set_Font_Size (Cr, 11.0);

      --  Every other row a shade lighter, as in the display
      Set_Source_Rgb (Cr, 0.10, 0.10, 0.13);
      Rectangle (Cr, 0.0, Row, W, Row);
      Rectangle (Cr, 0.0, Row * 3.0, W, Row);
      Fill (Cr);

      Set_Line_Join (Cr, Cairo_Line_Join_Round);
      Wave (0, 2, Clock_Line'Access, Yellow, "CLK");
      Wave (1, 1, UART'Access, Green, "TX");
      Wave (3, 1, Frame'Access, Violet, "CS");
      Wave (4, 8, PWM'Access, Blue, "PWM");

      --  The decoder's line, and under TX the bytes that have passed it,
      --  each a box from its start bit to its stop bit with its letter
      Set (Dim);
      Set_Line_Width (Cr, 1.0);
      Set_Dash (Cr, (2.0, 3.0), 0.0);
      Move_To (Cr, X_Decode, Row);
      Line_To (Cr, X_Decode, Row * 3.0);
      Stroke (Cr);
      Set_Dash (Cr, No_Dashes, 0.0);

      for Round in Round_First .. Round_First + 2 loop
         for I in 0 .. Message'Length - 1 loop
            declare
               Bit : constant Float :=
                 Float (Round * Round_Bits + I * Frame_Bits);
               X0  : constant Gdouble := X_Of (Bit);
               X1  : constant Gdouble := X_Of (Bit + Float (Frame_Bits));
               --  Appears as its stop bit passes the line
               Shown : constant Gdouble := Gdouble'Max
                 (0.0, Gdouble'Min (1.0, (X_Decode - X1) / 16.0 + 1.0));
            begin
               if X1 > 0.0 and then X0 < W and then Shown > 0.0 then
                  Set (Box, 0.25 * Shown);
                  Rectangle (Cr, X0 + 1.0, Row * 2.0 + 5.0, X1 - X0 - 2.0,
                             Row - 10.0);
                  Fill_Preserve (Cr);
                  Set (Box, 0.9 * Shown);
                  Set_Line_Width (Cr, 1.0);
                  Stroke (Cr);
                  Set_Source_Rgba (Cr, 1.0, 1.0, 1.0, Shown);
                  Set_Font_Size (Cr, 15.0);
                  Move_To (Cr, (X0 + X1) / 2.0 - 4.5, Row * 2.5 + 5.0);
                  Show_Text (Cr, (1 => Message (Message'First + I)));
                  Set_Font_Size (Cr, 11.0);
               end if;
            end;
         end loop;

         --  The trigger: where the frame begins
         declare
            X : constant Gdouble :=
              Gdouble'Floor (X_Of (Float (Round * Round_Bits))) + 0.5;
         begin
            if X > 0.0 and then X < W then
               Set (Red);
               Set_Line_Width (Cr, 1.0);
               Set_Dash (Cr, (4.0, 3.0), 0.0);
               Move_To (Cr, X, 0.0);
               Line_To (Cr, X, H);
               Stroke (Cr);
               Set_Dash (Cr, No_Dashes, 0.0);
               Move_To (Cr, X + 3.0, 11.0);
               Show_Text (Cr, "T");
            end if;
         end;
      end loop;

      Set (Dim);
      Move_To (Cr, W - 66.0, Row * 2.5 + 4.0);
      Show_Text (Cr, "UART 8N1");
      Set_Source_Rgb (Cr, 0.22, 0.22, 0.26);
      Set_Line_Width (Cr, 1.0);
      Rectangle (Cr, 0.5, 0.5, W - 1.0, H - 1.0);
      Stroke (Cr);
      return True;
   end On_Draw;

   function Tick return Boolean is
   begin
      Screen.Queue_Draw;
      return True;
   end Tick;

   procedure Show (Parent : Gtk_Window) is
      Dialog  : Gtk_Dialog;
      Content : Gtk_Box;
      Label   : Gtk_Label;
      Timer   : Glib.Main.G_Source_Id;
      Dummy   : Gtk_Widget;
      Result  : Gtk_Response_Type;
      pragma Unreferenced (Dummy, Result);

      procedure Add (Markup : String) is
      begin
         Gtk_New (Label);
         Label.Set_Markup (Markup);
         Content.Pack_Start (Label, Expand => False);
      end Add;
   begin
      Gtk_New (Dialog, "About LogicBridge", Parent, Modal);
      Content := Dialog.Get_Content_Area;
      Content.Set_Spacing (6);
      Content.Set_Border_Width (12);

      Add ("<span size='xx-large' weight='bold'>LogicBridge</span>");
      Add ("Version " & Server.Version);

      Gtk_New (Screen);
      Screen.Set_Size_Request (420, 200);
      Screen.On_Draw (On_Draw'Access);
      Content.Pack_Start (Screen, Expand => True, Fill => True, Padding => 6);

      Add ("Made by Ulrik Hørlyk Hjort");
      Add ("<small>Software for Kingst logic analyzers, in Ada.  "
           & "MIT licence.</small>");

      Dummy := Dialog.Add_Button ("Close", Gtk_Response_Close);
      Dialog.Show_All;

      Started := Clock;
      Timer := Glib.Main.Timeout_Add (33, Tick'Access);   --  about 30 frames a second
      Result := Dialog.Run;
      Glib.Main.Remove (Timer);
      Dialog.Destroy;
   end Show;

end About_Box;
