-- ***************************************************************************
--                      LogicBridge GUI - Main Window Body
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

with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Strings.Fixed;      use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;  use Ada.Strings.Unbounded;

with GNATCOLL.JSON;          use GNATCOLL.JSON;

with Gdk.Event;
with Gdk.Types;
with Gdk.Types.Keysyms;
with Glib;                   use Glib;
with Glib.Main;
with Gtk.Box;                use Gtk.Box;
with Gtk.Button;             use Gtk.Button;
with Gtk.Check_Button;       use Gtk.Check_Button;
with Gtk.Combo_Box;          use Gtk.Combo_Box;
with Gtk.Combo_Box_Text;     use Gtk.Combo_Box_Text;
with Gtk.GEntry;             use Gtk.GEntry;
with Gtk.Label;              use Gtk.Label;
with Gtk.Main;
with Gtk.Menu;               use Gtk.Menu;
with Gtk.Menu_Button;        use Gtk.Menu_Button;
with Gtk.Menu_Item;          use Gtk.Menu_Item;
with Gtk.Separator;          use Gtk.Separator;
with Gtk.Separator_Menu_Item;
with Gtk.Spin_Button;        use Gtk.Spin_Button;
with Gtk.Toggle_Button;      use Gtk.Toggle_Button;
with Gtk.Widget;             use Gtk.Widget;
with Gtk.Window;             use Gtk.Window;
with Gtk.Enums;              use Gtk.Enums;

with Interfaces;
with About_Box;
with Segment_Table;
with Decoders;
with Gui_Client;
with Units;                  use Units;
with Wave_View;
with Widgets;                use Widgets;

package body Main_Window is

   use type Interfaces.Unsigned_16;

   Win         : Gtk_Window;
   Status_Line : Gtk_Label;

   Rate_Box    : Gtk_Combo_Box_Text;
   Depth_Box   : Gtk_Combo_Box_Text;
   Threshold   : Gtk_Spin_Button;
   Pre_Spin    : Gtk_Spin_Button;
   Stream_Box  : Gtk_Check_Button;
   Gate_Box    : Gtk_Check_Button;
   Run_Button  : Gtk_Button;
   Repeat_Box  : Gtk_Check_Button;
   Logic_Box   : Gtk_Combo_Box_Text;
   All_Box     : Gtk_Check_Button;

   --  Capturing again and again, until Stop (or Repeat is turned off)
   Repeating   : Boolean := False;

   --  Thresholds for the usual logic levels: half the supply
   type Name_Access is access constant String;
   type Preset is record
      Name  : Name_Access;
      Volts : Gdouble;
   end record;
   Presets : constant array (0 .. 5) of Preset :=
     ((new String'("General 1.6 V"), 1.6),
      (new String'("5 V CMOS"), 2.5),
      (new String'("3.3 V CMOS"), 1.65),
      (new String'("2.5 V CMOS"), 1.25),
      (new String'("1.8 V CMOS"), 0.9),
      (new String'("1.2 V CMOS"), 0.6));
   Custom_Preset : constant := Presets'Last + 1;
   Setting_Logic : Boolean := False;   --  the two widgets follow each other

   Format_Box  : Gtk_Combo_Box_Text;

   PWM_On      : array (1 .. 2) of Gtk_Check_Button;
   PWM_Freq    : array (1 .. 2) of Gtk_GEntry;
   PWM_Duty    : array (1 .. 2) of Gtk_Spin_Button;

   type Value_List is array (Natural range <>) of Float;

   Rates : constant Value_List :=
     (1.0E3, 2.0E3, 5.0E3, 10.0E3, 20.0E3, 50.0E3, 100.0E3, 200.0E3,
      500.0E3, 1.0E6, 2.0E6, 5.0E6, 10.0E6, 20.0E6, 25.0E6, 50.0E6,
      100.0E6, 200.0E6);
   Default_Rate : constant := 12;   --  10 MHz

   Depths : constant array (Natural range <>) of Natural :=
     (10_000, 100_000, 1_000_000, 2_000_000, 5_000_000, 10_000_000,
      20_000_000, 50_000_000, 100_000_000, 200_000_000);
   Default_Depth : constant := 2;   --  1 M

   Max_Rate : Float := 200.0E6;

   procedure Say (Text : String) is
   begin
      Status_Line.Set_Text (Text);
   end Say;

   function Img (N : Integer) return String is
     (Trim (N'Image, Ada.Strings.Left));

   procedure On_Clear_Decoders (Self : access Gtk_Button_Record'Class) is
      pragma Unreferenced (Self);
   begin
      Decoders.Remove_All;
   end On_Clear_Decoders;

   procedure On_Format (Self : access Gtk_Combo_Box_Record'Class) is
      pragma Unreferenced (Self);
   begin
      Decoders.Set_Format (Format_Box.Get_Active_Text);
   end On_Format;

   -- -------------------------------------------------------------------------
   --  Capturing
   -- -------------------------------------------------------------------------

   procedure Start_Capture;

   function Repeat_Later return Boolean is
   begin
      if Repeating and then Repeat_Box.Get_Active then
         Start_Capture;
      else
         Repeating := False;
         Run_Button.Set_Sensitive (True);
      end if;
      return False;   --  once
   end Repeat_Later;

   procedure On_Capture_Reply (Reply : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
      Dummy : Glib.Main.G_Source_Id;
   begin
      if not Get (Reply, "ok") then
         Say ("Capture failed: " & String'(Get (Reply, "error")));
         Wave_View.Set_Status ("");
         Repeating := False;
      end if;
      if Repeating and then Repeat_Box.Get_Active then
         --  A moment for the display and the decoders, then again
         Dummy := Glib.Main.Timeout_Add (150, Repeat_Later'Access);
      else
         Repeating := False;
         Run_Button.Set_Sensitive (True);
      end if;
   end On_Capture_Reply;

   procedure Start_Capture is
      Req : constant JSON_Value := Create_Object;
   begin
      if Wave_View.Enabled = 0 then
         Say ("Turn on at least one channel: click its label");
         Repeating := False;
         Run_Button.Set_Sensitive (True);
         return;
      end if;
      Set_Field (Req, "rate", Integer (Rates (Integer (Rate_Box.Get_Active))));
      Set_Field (Req, "samples", Depths (Integer (Depth_Box.Get_Active)));
      Set_Field (Req, "channels",
                 Integer (Wave_View.Enabled or Decoders.Used_Channels));
      Set_Field (Req, "threshold", Float (Threshold.Get_Value));
      Set_Field (Req, "pre", Integer (Pre_Spin.Get_Value));
      Set_Field (Req, "trigger", Wave_View.Trigger);
      Set_Field (Req, "stop_on", Wave_View.Stop_On);
      Set_Field (Req, "stream", Stream_Box.Get_Active);
      Set_Field (Req, "gate", Gate_Box.Get_Active);
      if Kind (Decoders.Match_Request) = JSON_Object_Type then
         Set_Field (Req, "match", Decoders.Match_Request);
      end if;
      if Gate_Box.Get_Active
        and then (Wave_View.Trigger = "" or else Wave_View.Stop_On = "")
      then
         Say ("Segments need a trigger, where each starts, and a stop "
              & "condition, where it ends: set them in a channel's menu");
         return;
      end if;
      Run_Button.Set_Sensitive (False);
      Gui_Client.Request ("capture", Req, On_Capture_Reply'Access);
   end Start_Capture;

   --  Run, from the button or the space bar
   procedure Run is
   begin
      if Run_Button.Get_Sensitive then
         Repeating := Repeat_Box.Get_Active;
         Start_Capture;
      end if;
   end Run;

   procedure On_Run (Self : access Gtk_Button_Record'Class) is
      pragma Unreferenced (Self);
   begin
      Run;
   end On_Run;

   procedure On_Stop (Self : access Gtk_Button_Record'Class) is
      pragma Unreferenced (Self);
   begin
      Repeating := False;
      Gui_Client.Request ("stop");
   end On_Stop;

   --  The channels' names, as {"1": "TX"}
   function Names return JSON_Value is
      Result : constant JSON_Value := Create_Object;
   begin
      for Ch in 0 .. 15 loop
         if Wave_View.Channel_Name (Ch) /= "" then
            Set_Field (Result, Img (Ch), Wave_View.Channel_Name (Ch));
         end if;
      end loop;
      return Result;
   end Names;

   procedure On_Logic (Self : access Gtk_Combo_Box_Record'Class) is
      pragma Unreferenced (Self);
      Choice : constant Integer := Integer (Logic_Box.Get_Active);
   begin
      if not Setting_Logic and then Choice in Presets'Range then
         Setting_Logic := True;
         Threshold.Set_Value (Presets (Choice).Volts);
         Setting_Logic := False;
      end if;
   end On_Logic;

   procedure On_Threshold (Self : access Gtk_Spin_Button_Record'Class) is
      pragma Unreferenced (Self);
      Choice : Gint := Custom_Preset;
   begin
      if Setting_Logic then
         return;
      end if;
      for I in Presets'Range loop
         if abs (Presets (I).Volts - Threshold.Get_Value) < 0.005 then
            Choice := Gint (I);
         end if;
      end loop;
      Setting_Logic := True;
      Logic_Box.Set_Active (Choice);
      Setting_Logic := False;
   end On_Threshold;

   procedure On_All_Channels (Self : access Gtk_Toggle_Button_Record'Class) is
      pragma Unreferenced (Self);
   begin
      Wave_View.Show_All_Channels (All_Box.Get_Active);
   end On_All_Channels;

   procedure On_Saved (Reply : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
   begin
      if Get (Reply, "ok") then
         Say ("Saved " & String'(Get (Reply, "path")));
      else
         Say ("Save failed: " & String'(Get (Reply, "error")));
      end if;
   end On_Saved;

   procedure On_Save (Self : access Gtk_Menu_Item_Record'Class) is
      pragma Unreferenced (Self);
      Name : constant String := Ask_File_Name ("Save capture as VCD",
                                               "capture.vcd");
      Req  : constant JSON_Value := Create_Object;
   begin
      if Name /= "" then
         Set_Field (Req, "path", Name);
         Set_Field (Req, "names", Names);
         Gui_Client.Request ("save", Req, On_Saved'Access);
      end if;
   end On_Save;

   procedure On_Save_PNG (Self : access Gtk_Menu_Item_Record'Class) is
      pragma Unreferenced (Self);
      Name : constant String := Ask_File_Name ("Save the display as PNG",
                                               "capture.png");
   begin
      if Name /= "" then
         Wave_View.Save_PNG (Name);
         Say ("Saved " & Name);
      end if;
   exception
      when others =>
         Say ("Cannot write " & Name);
   end On_Save_PNG;

   procedure On_Save_CSV (Self : access Gtk_Menu_Item_Record'Class) is
      pragma Unreferenced (Self);
      Name : constant String := Ask_File_Name ("Save decoded data as CSV",
                                               "decoded.csv");
   begin
      if Name /= "" then
         Decoders.Save_CSV (Name);
         Say ("Saved " & Name);
      end if;
   exception
      when others =>
         Say ("Cannot write " & Name);
   end On_Save_CSV;

   -- -------------------------------------------------------------------------
   --  PWM outputs
   -- -------------------------------------------------------------------------

   procedure Send_PWM (Ch : Positive) is
      Req  : constant JSON_Value := Create_Object;
      Freq : Float;
   begin
      begin
         Freq := Float'Value (PWM_Freq (Ch).Get_Text);
      exception
         when Constraint_Error =>
            Say ("PWM" & Ch'Image & ": the frequency must be a number (Hz)");
            return;
      end;
      Set_Field (Req, "ch", Ch);
      Set_Field (Req, "on", PWM_On (Ch).Get_Active);
      Set_Field (Req, "freq", Freq);
      Set_Field (Req, "duty", Float (PWM_Duty (Ch).Get_Value));
      Gui_Client.Request ("pwm", Req);
   end Send_PWM;

   procedure On_PWM_Toggle (Self : access Gtk_Toggle_Button_Record'Class) is
   begin
      for Ch in PWM_On'Range loop
         if Gtk_Toggle_Button (PWM_On (Ch)) = Gtk_Toggle_Button (Self) then
            Send_PWM (Ch);
         end if;
      end loop;
   end On_PWM_Toggle;

   procedure On_PWM_Entry (Self : access Gtk_Entry_Record'Class) is
   begin
      for Ch in PWM_Freq'Range loop
         if Gtk_Entry (PWM_Freq (Ch)) = Gtk_Entry (Self)
           and then PWM_On (Ch).Get_Active
         then
            Send_PWM (Ch);
         end if;
      end loop;
   end On_PWM_Entry;

   procedure On_PWM_Duty (Self : access Gtk_Spin_Button_Record'Class) is
   begin
      for Ch in PWM_Duty'Range loop
         if PWM_Duty (Ch) = Gtk_Spin_Button (Self)
           and then PWM_On (Ch).Get_Active
         then
            Send_PWM (Ch);
         end if;
      end loop;
   end On_PWM_Duty;

   -- -------------------------------------------------------------------------
   --  Setup files: the capture settings, channels, triggers, decoders and
   --  the view, as JSON
   -- -------------------------------------------------------------------------

   Pending_View  : JSON_Value := JSON_Null;   --  to show at the next capture
   Pending_Setup : JSON_Value := JSON_Null;   --  to apply once connected

   function Current_Setup return JSON_Value is
      Result : constant JSON_Value := Create_Object;
      View   : constant JSON_Value := Create_Object;
      First, Last : Natural;
   begin
      Set_Field (Result, "rate", Integer (Rates (Integer (Rate_Box.Get_Active))));
      Set_Field (Result, "samples", Depths (Integer (Depth_Box.Get_Active)));
      Set_Field (Result, "threshold", Float (Threshold.Get_Value));
      Set_Field (Result, "pre", Integer (Pre_Spin.Get_Value));
      Set_Field (Result, "stream", Stream_Box.Get_Active);
      Set_Field (Result, "gate", Gate_Box.Get_Active);
      Set_Field (Result, "match", Decoders.Match_Setup);
      Set_Field (Result, "channels", Integer (Wave_View.Enabled));
      Set_Field (Result, "trigger", Wave_View.Trigger);
      Set_Field (Result, "stop_on", Wave_View.Stop_On);
      Set_Field (Result, "format", Format_Box.Get_Active_Text);
      Set_Field (Result, "decoders", Create (Decoders.Setup));
      Set_Field (Result, "names", Names);
      Set_Field (Result, "all_channels", All_Box.Get_Active);
      Set_Field (Result, "repeat", Repeat_Box.Get_Active);
      Wave_View.View_Range (First, Last);
      if Last > First then
         --  From the trigger, if there is one: captures differ in where
         --  it falls, but not in what is around it
         declare
            T : constant Integer := Wave_View.Trigger_Sample;
            Zero : constant Integer := Integer'Max (0, T);
         begin
            Set_Field (View, "first", First - Zero);
            Set_Field (View, "last", Last - Zero);
            if T >= 0 then
               Set_Field (View, "relative", "trigger");
            end if;
         end;
         Set_Field (Result, "view", View);
      end if;
      return Result;
   end Current_Setup;

   --  The index of the value closest to X
   function Nearest (Values : Value_List; X : Float) return Gint is
      Best : Natural := Values'First;
   begin
      for I in Values'Range loop
         if abs (Values (I) - X) < abs (Values (Best) - X) then
            Best := I;
         end if;
      end loop;
      return Gint (Best - Values'First);
   end Nearest;

   procedure Apply_Setup (Setup : JSON_Value) is
      function Has (Name : String) return Boolean is
        (Has_Field (Setup, Name));
      function Num (Name : String) return Float is
        (if Kind (Get (Setup, Name)) = JSON_Int_Type
         then Float (Integer'(Get (Setup, Name)))
         else Float (Get_Long_Float (Setup, Name)));
   begin
      if Has ("rate") then
         Rate_Box.Set_Active (Nearest (Rates, Num ("rate")));
      end if;
      if Has ("samples") then
         declare
            D : Value_List (Depths'Range);
         begin
            for I in Depths'Range loop
               D (I) := Float (Depths (I));
            end loop;
            Depth_Box.Set_Active (Nearest (D, Num ("samples")));
         end;
      end if;
      if Has ("threshold") then
         Threshold.Set_Value (Gdouble (Num ("threshold")));
      end if;
      if Has ("pre") then
         Pre_Spin.Set_Value (Gdouble (Num ("pre")));
      end if;
      if Has ("stream") then
         Stream_Box.Set_Active (Get (Setup, "stream"));
      end if;
      if Has ("gate") then
         Gate_Box.Set_Active (Get (Setup, "gate"));
      end if;
      if Has ("channels") then
         Wave_View.Set_Enabled
           (Interfaces.Unsigned_16 (Integer'(Get (Setup, "channels"))));
      end if;
      if Has ("trigger") then
         Wave_View.Set_Trigger (Get (Setup, "trigger"));
      end if;
      if Has ("stop_on") then
         Wave_View.Set_Stop_On (Get (Setup, "stop_on"));
      end if;
      if Has ("format") then
         declare
            F : constant String := Get (Setup, "format");
         begin
            Format_Box.Set_Active
              (if F = "ascii" then 1 elsif F = "dec" then 2 else 0);
         end;
      end if;
      if Has ("names") and then Kind (Get (Setup, "names")) = JSON_Object_Type
      then
         for Ch in 0 .. 15 loop
            Wave_View.Set_Channel_Name
              (Ch, (if Has_Field (Get (Setup, "names"), Img (Ch))
                    then Get (Get (Setup, "names"), Img (Ch)) else ""));
         end loop;
      end if;
      if Has ("all_channels") then
         All_Box.Set_Active (Get (Setup, "all_channels"));
      end if;
      if Has ("repeat") then
         Repeat_Box.Set_Active (Get (Setup, "repeat"));
      end if;
      if Has ("decoders") then
         Decoders.Load (Get (Setup, "decoders"));
      end if;
      Decoders.Load_Match (if Has ("match") then Get (Setup, "match") else JSON_Null);
      Pending_View := (if Has ("view") then Get (Setup, "view") else JSON_Null);
   end Apply_Setup;

   --  Show the setup's view, if it has one waiting, and run the decoders.
   --  New: a new capture, after which the view is no longer waiting; a
   --  setup loaded shows its view on the capture there is, and again on
   --  the next.
   procedure Capture_Shown (New_Capture : Boolean := True) is
   begin
      if Kind (Pending_View) = JSON_Object_Type then
         declare
            Zero : constant Integer :=
              (if Has_Field (Pending_View, "relative")
                 and then Wave_View.Trigger_Sample >= 0
               then Wave_View.Trigger_Sample else 0);
         begin
            Wave_View.Show_Range
              (Zero + Integer'(Get (Pending_View, "first")),
               Zero + Integer'(Get (Pending_View, "last")));
         end;
         if New_Capture then
            Pending_View := JSON_Null;
         end if;
      end if;
      Decoders.Run_All;
   end Capture_Shown;

   --  Where the session is kept between runs
   function Session_File return String is
      package Env renames Ada.Environment_Variables;
      Config : constant String :=
        (if Env.Exists ("XDG_CONFIG_HOME") and then Env.Value ("XDG_CONFIG_HOME") /= ""
         then Env.Value ("XDG_CONFIG_HOME")
         elsif Env.Exists ("HOME") then Env.Value ("HOME") & "/.config"
         else "");
   begin
      return (if Config = "" then "" else Config & "/logicbridge/session.json");
   end Session_File;

   procedure Save_Session is
      Name : constant String := Session_File;
   begin
      if Name /= "" then
         Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Name));
         Write_File (Name, Write (Current_Setup, Compact => False) & ASCII.LF);
      end if;
   exception
      when others =>
         null;   --  a session that cannot be kept is not worth a complaint
   end Save_Session;

   procedure On_Save_Setup (Self : access Gtk_Menu_Item_Record'Class) is
      pragma Unreferenced (Self);
      Name : constant String := Ask_File_Name ("Save setup", "setup.json");
   begin
      if Name /= "" then
         Write_File (Name, Write (Current_Setup, Compact => False) & ASCII.LF);
         Say ("Saved the setup to " & Name);
      end if;
   end On_Save_Setup;

   procedure Load_Setup_File (Name : String) is
      Setup : constant JSON_Value := Read (Read_File (Name));
   begin
      Apply_Setup (Setup);
      Say ("Loaded the setup " & Name);
      Capture_Shown (New_Capture => False);
   exception
      when others =>
         Say ("Cannot read the setup " & Name);
   end Load_Setup_File;

   procedure On_Save_Segments (Self : access Gtk_Menu_Item_Record'Class) is
      pragma Unreferenced (Self);
   begin
      if Wave_View.Segment_Count = 0 then
         Say ("The capture has no segments");
         return;
      end if;
      declare
         Name : constant String := Ask_File_Name ("Save segments as CSV",
                                                  "segments.csv");
      begin
         if Name /= "" then
            Segment_Table.Save_CSV (Name);
            Say ("Saved " & Name);
         end if;
      exception
         when others =>
            Say ("Cannot write " & Name);
      end;
   end On_Save_Segments;

   procedure On_About (Self : access Gtk_Menu_Item_Record'Class) is
      pragma Unreferenced (Self);
   begin
      About_Box.Show (Win);
   end On_About;

   procedure On_Load_Setup (Self : access Gtk_Menu_Item_Record'Class) is
      pragma Unreferenced (Self);
      Name : constant String := Ask_Open_File ("Load setup");
   begin
      if Name /= "" then
         Load_Setup_File (Name);
      end if;
   end On_Load_Setup;

   -- -------------------------------------------------------------------------
   --  Server events
   -- -------------------------------------------------------------------------

   --  Where the capture stopped, for the status line
   function Stop_Text (Info : JSON_Value) return String is
   begin
      if Has_Field (Info, "segments")
        and then Integer'(Get (Info, "segments")) > 0
      then
         return " in" & Integer'(Get (Info, "segments"))'Image
           & " segments, over "
           & Eng (Float (Get_Long_Float (Info, "stream_seconds")), "s");
      elsif Has_Field (Info, "stop_sample")
        and then Kind (Get (Info, "stop_sample")) = JSON_Int_Type
      then
         declare
            T : constant Integer :=
              (if Kind (Get (Info, "trigger_sample")) = JSON_Int_Type
               then Get (Info, "trigger_sample") else 0);
            S : constant Integer := Get (Info, "stop_sample");
         begin
            return ", stopped "
              & Eng (Float (S - T) / Float (Integer'(Get (Info, "rate"))), "s")
              & (if T > 0 then " after the trigger" else " after the start");
         end;
      elsif Has_Field (Info, "stop_on")
        and then String'(Get (Info, "stop_on")) /= ""
      then
         return "; the stop condition was not met";
      end if;
      return "";
   end Stop_Text;

   procedure On_Event (Message : JSON_Value; Payload : String) is
      pragma Unreferenced (Payload);
      Event : constant String := Get (Message, "event");
   begin
      if Event = "hello" then
         declare
            Model : constant JSON_Value := Get (Message, "model");
            Name  : constant String := Get (Model, "name");
            Busy  : constant String := Get (Message, "busy");
         begin
            Max_Rate := Float (Integer'(Get (Model, "max_rate")));
            Win.Set_Title ("LogicBridge - " & Name
                           & (if String'(Get (Message, "source")) = "sim"
                              then " (simulated)" else ""));
            Say ("Connected: " & Name & ", " & Eng (Max_Rate, "Hz")
                 & ", made " & String'(Get (Model, "made")));
            Wave_View.Set_Capture (Get (Message, "capture"));
            if Kind (Pending_Setup) = JSON_Object_Type then
               Apply_Setup (Pending_Setup);
               Pending_Setup := JSON_Null;
            end if;
            if Kind (Get (Message, "capture")) = JSON_Object_Type then
               Capture_Shown (New_Capture => False);
            end if;
            if Busy = "capture" then
               Wave_View.Set_Status ("capturing ...");
            end if;
         end;
      elsif Event = "progress" and then Has_Field (Message, "searching") then
         Wave_View.Set_Status
           ("looking for the decoded data, "
            & Eng (Float (Get_Long_Float (Message, "seconds")), "s") & " ...");
      elsif Event = "progress" then
         Wave_View.Set_Status
           (Img (Integer'(Get (Message, "segments"))) & " segments in "
            & Eng (Float (Get_Long_Float (Message, "seconds")), "s") & " ...");
      elsif Event = "capturing" then
         Wave_View.Set_Status
           (if Has_Field (Message, "match") and then Get (Message, "match")
            then "looking for the decoded data ..."
            elsif Has_Field (Message, "gate") and then Get (Message, "gate")
            then "looking for segments ..."
            elsif String'(Get (Message, "trigger")) /= ""
            then "waiting for trigger ..." else "capturing ...");
         Say ("Capturing" & Integer'(Get (Message, "samples"))'Image
              & " samples at "
              & Eng (Float (Integer'(Get (Message, "rate"))), "Hz"));
      elsif Event = "capture" then
         declare
            Info : constant JSON_Value := Get (Message, "capture");
         begin
            Wave_View.Set_Status ("");
            Wave_View.Set_Capture (Info, Keep_View => True);
            Say ("Captured" & Integer'(Get (Info, "samples"))'Image
                 & " samples at "
                 & Eng (Float (Integer'(Get (Info, "rate"))), "Hz")
                 & (if Kind (Get (Info, "trigger_sample")) = JSON_Int_Type
                    then ", triggered" else "")
                 & Stop_Text (Info));
            Capture_Shown;
         end;
      elsif Event = "capture_failed" then
         Wave_View.Set_Status ("");
      end if;
   end On_Event;

   procedure On_Error (Text : String) is
   begin
      Say (Text);
   end On_Error;

   function Poll return Boolean is
   begin
      Gui_Client.Poll;
      return True;
   end Poll;

   --  Ctrl+Q closes the window
   function On_Window_Key
     (Self  : access Gtk_Widget_Record'Class;
      Event : Gdk.Event.Gdk_Event_Key) return Boolean
   is
      pragma Unreferenced (Self);
      use Gdk.Types;
   begin
      if (Event.State and Control_Mask) /= 0
        and then (Event.Keyval = Gdk.Types.Keysyms.GDK_LC_q
                  or else Event.Keyval = Gdk.Types.Keysyms.GDK_Q)
      then
         Win.Destroy;
         return True;
      end if;
      return False;
   end On_Window_Key;

   procedure On_Destroy (Self : access Gtk_Widget_Record'Class) is
      pragma Unreferenced (Self);
   begin
      Save_Session;
      Gtk.Main.Main_Quit;
   end On_Destroy;

   -- -------------------------------------------------------------------------

   procedure Create (Setup_File : String := "") is
      Main_Box : Gtk_Vbox;
      Row      : Gtk_Hbox;
      Dummy    : Glib.Main.G_Source_Id;

      procedure Add (Widget : access Gtk_Widget_Record'Class) is
      begin
         Row.Pack_Start (Widget, Expand => False, Fill => False, Padding => 2);
      end Add;

      procedure Separator is
         S : Gtk_Separator;
      begin
         Gtk_New (S, Orientation_Vertical);
         Row.Pack_Start (S, Expand => False, Fill => True, Padding => 6);
      end Separator;

      function Items (Values : String) return Gtk_Combo_Box_Text is
        (New_Combo (Values));

      --  The File menu: what is saved and loaded
      function File_Menu return Gtk_Menu_Button is
         Button : Gtk_Menu_Button;
         Menu   : Gtk_Menu;

         procedure Item (Label, Tip : String;
                         Handler : Cb_Gtk_Menu_Item_Void) is
            It : Gtk_Menu_Item;
         begin
            Gtk_New (It, Label);
            It.Set_Tooltip_Text (Tip);
            It.On_Activate (Handler);
            Menu.Append (It);
         end Item;
      begin
         Gtk_New (Menu);
         Item ("Save the capture as VCD ...",
               "For GTKWave, PulseView and others; written by the server",
               On_Save'Access);
         Item ("Save the display as PNG ...", "A picture of the display as it is",
               On_Save_PNG'Access);
         Item ("Save decoded data as CSV ...",
               "The decoded items the table shows", On_Save_CSV'Access);
         Item ("Save setup ...",
               "Settings, channels, names, triggers, decoders and the view",
               On_Save_Setup'Access);
         Item ("Save segments as CSV ...",
               "A gated capture's segments: start, length, the gap before",
               On_Save_Segments'Access);
         Item ("Load setup ...", "", On_Load_Setup'Access);
         declare
            Line : Gtk.Separator_Menu_Item.Gtk_Separator_Menu_Item;
         begin
            Gtk.Separator_Menu_Item.Gtk_New (Line);
            Menu.Append (Line);
         end;
         Item ("About LogicBridge ...", "", On_About'Access);
         Menu.Show_All;
         Gtk_New (Button);
         Button.Set_Label ("File");
         Button.Set_Popup (Menu);
         return Button;
      end File_Menu;
   begin
      Gtk_New (Win);
      Win.Set_Title ("LogicBridge");
      Win.Set_Default_Size (1280, 800);
      Win.On_Destroy (On_Destroy'Access);
      Win.On_Key_Press_Event (On_Window_Key'Access);
      Widgets.Set_Parent (Win);

      Gtk_New_Vbox (Main_Box, Spacing => 4);
      Win.Add (Main_Box);

      --  Capture settings
      Gtk_New_Hbox (Row, Spacing => 4);
      Main_Box.Pack_Start (Row, Expand => False, Fill => False, Padding => 2);
      Run_Button := New_Button ("Run", On_Run'Access);
      Run_Button.Set_Tooltip_Text ("Capture (Space, with the pointer in the display)");
      Add (Run_Button);
      Add (New_Button ("Stop", On_Stop'Access));
      Gtk_New (Repeat_Box, "Repeat");
      Repeat_Box.Set_Tooltip_Text
        ("Capture again and again, keeping the view, until Stop");
      Add (Repeat_Box);
      Separator;
      Add (New_Label ("Rate"));
      declare
         Text : Unbounded_String;
      begin
         for R of Rates loop
            Append (Text, (if Length (Text) > 0 then "|" else "")
                    & Eng (R, "Hz"));
         end loop;
         Rate_Box := Items (To_String (Text));
      end;
      Rate_Box.Set_Active (Default_Rate);
      Add (Rate_Box);
      Add (New_Label ("Samples"));
      Depth_Box := Items ("10 k|100 k|1 M|2 M|5 M|10 M|20 M|50 M|100 M|200 M");
      Depth_Box.Set_Active (Default_Depth);
      Add (Depth_Box);
      Add (New_Label ("Logic"));
      declare
         Text : Unbounded_String;
      begin
         for P of Presets loop
            Append (Text, P.Name.all & "|");
         end loop;
         Logic_Box := Items (To_String (Text) & "Other");
      end;
      Logic_Box.Set_Active (0);
      Logic_Box.Set_Tooltip_Text ("The input threshold, by the logic's supply");
      Logic_Box.On_Changed (On_Logic'Access);
      Add (Logic_Box);
      Threshold := New_Spin (-4.0, 4.0, 0.05, 2);
      Threshold.Set_Value (1.6);
      Threshold.Set_Tooltip_Text ("The input threshold, V");
      Threshold.On_Value_Changed (On_Threshold'Access);
      Add (Threshold);
      Add (New_Label ("V"));
      Add (New_Label ("Pre-trigger %"));
      Pre_Spin := New_Spin (0.0, 100.0, 5.0, 0);
      Pre_Spin.Set_Value (10.0);
      Add (Pre_Spin);
      Gtk_New (Stream_Box, "Stream");
      Stream_Box.Set_Tooltip_Text
        ("Stream over USB instead of capturing into the analyzer's memory"
         & " (no hardware trigger)");
      Add (Stream_Box);
      Gtk_New (Gate_Box, "Segments");
      Gate_Box.Set_Tooltip_Text
        ("Stream, and keep every stretch from the trigger to the stop "
         & "condition, until Samples are full or Stop (PageDown, PageUp: "
         & "from segment to segment)");
      Add (Gate_Box);

      --  The display, decoders, PWM outputs and files
      Gtk_New_Hbox (Row, Spacing => 4);
      Main_Box.Pack_Start (Row, Expand => False, Fill => False, Padding => 2);
      Add (File_Menu);
      Separator;
      Gtk_New (All_Box, "All channels");
      All_Box.Set_Tooltip_Text
        ("Rows for all 16 channels, not only those on, captured or decoded");
      All_Box.On_Toggled (On_All_Channels'Access);
      Add (All_Box);
      Add (New_Label ("Decoded values"));
      Format_Box := Items ("hex|ascii|dec");
      Format_Box.Set_Active (0);
      Format_Box.On_Changed (On_Format'Access);
      Add (Format_Box);
      declare
         Clear : constant Gtk_Button :=
           New_Button ("Remove decoders", On_Clear_Decoders'Access);
      begin
         Clear.Set_Tooltip_Text
           ("Decoders are set per channel: right-click a channel's label");
         Add (Clear);
      end;

      Separator;
      for Ch in PWM_On'Range loop
         Gtk_New (PWM_On (Ch), "PWM" & Img (Ch));
         PWM_On (Ch).On_Toggled (On_PWM_Toggle'Access);
         Add (PWM_On (Ch));
         Gtk_New (PWM_Freq (Ch));
         PWM_Freq (Ch).Set_Width_Chars (9);
         PWM_Freq (Ch).Set_Text ("1000");
         PWM_Freq (Ch).Set_Tooltip_Text ("Frequency in Hz; Enter applies it");
         PWM_Freq (Ch).On_Activate (On_PWM_Entry'Access);
         Add (PWM_Freq (Ch));
         Add (New_Label ("Hz"));
         PWM_Duty (Ch) := New_Spin (0.0, 100.0, 5.0, 0);
         PWM_Duty (Ch).Set_Value (50.0);
         PWM_Duty (Ch).On_Value_Changed (On_PWM_Duty'Access);
         Add (PWM_Duty (Ch));
         Add (New_Label ("%"));
      end loop;

      Main_Box.Pack_Start (Wave_View.Create, Expand => True, Fill => True);
      declare
         Tables : Gtk_Hbox;
      begin
         Gtk_New_Hbox (Tables, Spacing => 8);
         Tables.Pack_Start (Decoders.Create_List, Expand => True, Fill => True);
         Tables.Pack_Start (Segment_Table.Create, Expand => False, Fill => True);
         Main_Box.Pack_Start (Tables, Expand => False, Fill => True);
      end;
      Wave_View.On_Segments_Changed (Segment_Table.Refresh'Access);
      Status_Line := New_Label ("Connecting ...");
      Main_Box.Pack_Start (Status_Line, Expand => False, Fill => False,
                           Padding => 2);

      Decoders.Set_Parent (Win);
      Decoders.On_Report (Say'Access);
      Wave_View.On_Label_Menu (Decoders.Show_Menu'Access);
      Wave_View.On_Run (Run'Access);
      Gui_Client.Set_Event_Handler (On_Event'Access);
      Gui_Client.Set_Error_Handler (On_Error'Access);

      --  The setup asked for, or else the session as it was left
      declare
         Name : constant String :=
           (if Setup_File /= "" then Setup_File else Session_File);
      begin
         if Name /= "" and then Ada.Directories.Exists (Name) then
            Pending_Setup := Read (Read_File (Name));
         elsif Setup_File /= "" then
            Say ("Cannot read the setup " & Setup_File);
         end if;
      exception
         when others =>
            Say ("Cannot read the setup " & Name);
      end;
      Dummy := Glib.Main.Timeout_Add (20, Poll'Access);
      Win.Show_All;
      Decoders.After_Show;
      Segment_Table.Refresh;
   end Create;

end Main_Window;
