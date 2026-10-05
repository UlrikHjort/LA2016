-- ***************************************************************************
--                      Kingst - Command Line Tool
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

--  la-cli: talk to a Kingst logic analyzer from the command line.
--
--    la-cli info                          model, firmware, run state
--    la-cli pins [N]                      print the input levels N times
--    la-cli pwm 1|2 FREQ [DUTY] | off     drive a PWM output
--    la-cli capture [options]             capture, summarise, save VCD
--        -r RATE      sample rate, e.g. 10M, 500k (default 1M)
--        -n SAMPLES   sample count, e.g. 1M (default 100k)
--        -c CHANNELS  e.g. 0-3,8 (default 0-7)
--        -t VOLTS     input threshold (default 1.6)
--        -o FILE      write a VCD file
--        --pwm FREQ   also drive PWM1 at FREQ (50 %) for a self-test
--        --stream     stream over USB instead of using the analyzer's
--                     memory (the only mode on models without memory)
--        --trigger T  e.g. 0r,3h: D0 rising and D3 high (r f h l)
--        --pre PCT    share of samples before the trigger (default 10)
--    Global: -f DIR   firmware directory;  -v  say what happens

with Ada.Calendar;       use Ada.Calendar;
with Ada.Command_Line;   use Ada.Command_Line;
with Ada.Exceptions;     use Ada.Exceptions;
with Ada.Strings.Fixed;  use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;  use Ada.Strings.Unbounded;
with Ada.Text_IO;        use Ada.Text_IO;
with Interfaces;         use Interfaces;
with Kingst;             use Kingst;
with Kingst.Device;      use Kingst.Device;
with Kingst.VCD;

procedure La_Cli is

   Usage_Error : exception;

   Verbose      : Boolean := False;
   Firmware_Dir : Unbounded_String;
   Args         : array (1 .. Argument_Count) of Unbounded_String;
   Arg_Count    : Natural := 0;

   procedure Log (Message : String) is
   begin
      if Verbose then
         Put_Line (Standard_Error, "  " & Message);
      end if;
   end Log;

   function Hex16 (V : Unsigned_16) return String is
      Digits_Of : constant String := "0123456789abcdef";
      S : String (1 .. 4);
   begin
      for I in S'Range loop
         S (I) := Digits_Of
           (Natural (Shift_Right (V, 4 * (4 - I)) and 15) + 1);
      end loop;
      return "0x" & S;
   end Hex16;

   function Bits16 (V : Unsigned_16) return String is
      S : String (1 .. 16);
   begin
      for Ch in 0 .. 15 loop
         S (16 - Ch) := (if (V and Shift_Left (1, Ch)) /= 0 then '1'
                         else '0');
      end loop;
      return S;
   end Bits16;

   --  "10M", "500k", "1.5k", "2000" as a number
   function Parse_Number (S : String) return Float is
      Last : Character := S (S'Last);
      Mult : Float := 1.0;
      Body_Last : Natural := S'Last;
   begin
      case Last is
         when 'k' | 'K' => Mult := 1.0E3;
         when 'M' | 'm' => Mult := 1.0E6;
         when 'G' | 'g' => Mult := 1.0E9;
         when others    => Last := ' ';
      end case;
      if Last /= ' ' then
         Body_Last := S'Last - 1;
      end if;
      declare
         Num : constant String := S (S'First .. Body_Last);
      begin
         if Index (Num, ".") = 0 then
            return Float (Long_Long_Integer'Value (Num)) * Mult;
         else
            return Float'Value (Num) * Mult;
         end if;
      end;
   exception
      when Constraint_Error =>
         raise Usage_Error with "not a number: " & S;
   end Parse_Number;

   --  "0-3,8" as a channel mask
   function Parse_Channels (S : String) return Channel_Mask is
      Mask  : Channel_Mask := 0;
      First : Natural := S'First;
   begin
      while First <= S'Last loop
         declare
            Comma : constant Natural := Index (S (First .. S'Last), ",");
            Last  : constant Natural :=
              (if Comma = 0 then S'Last else Comma - 1);
            Item  : constant String := S (First .. Last);
            Dash  : constant Natural := Index (Item, "-");
            Lo, Hi : Channel_Index;
         begin
            if Dash = 0 then
               Lo := Channel_Index'Value (Item);
               Hi := Lo;
            else
               Lo := Channel_Index'Value (Item (Item'First .. Dash - 1));
               Hi := Channel_Index'Value (Item (Dash + 1 .. Item'Last));
            end if;
            for Ch in Lo .. Hi loop
               Mask := Mask or Shift_Left (1, Ch);
            end loop;
            First := Last + 2;
         end;
      end loop;
      return Mask;
   exception
      when Constraint_Error =>
         raise Usage_Error with "bad channel list: " & S;
   end Parse_Channels;

   --  "0r,3h": channel 0 rising, channel 3 high (l = low, f = falling)
   function Parse_Trigger (S : String) return Trigger_Spec is
      T     : Trigger_Spec := No_Trigger;
      First : Natural := S'First;
   begin
      while First <= S'Last loop
         declare
            Comma : constant Natural := Index (S (First .. S'Last), ",");
            Last  : constant Natural :=
              (if Comma = 0 then S'Last else Comma - 1);
            Ch    : constant Channel_Index :=
              Channel_Index'Value (S (First .. Last - 1));
         begin
            case S (Last) is
               when 'r' => T (Ch) := Rising;
               when 'f' => T (Ch) := Falling;
               when 'h' => T (Ch) := High;
               when 'l' => T (Ch) := Low;
               when others =>
                  raise Usage_Error with "bad trigger: " & S;
            end case;
            First := Last + 2;
         end;
      end loop;
      if not Is_Valid (T) then
         raise Usage_Error with "at most one edge in a trigger";
      end if;
      return T;
   exception
      when Constraint_Error =>
         raise Usage_Error with "bad trigger: " & S;
   end Parse_Trigger;

   function Img (X : Float; Aft : Natural := 3) return String is
      package F_IO is new Ada.Text_IO.Float_IO (Float);
      S : String (1 .. 32);
   begin
      F_IO.Put (S, X, Aft => Aft, Exp => 0);
      return Trim (S, Ada.Strings.Left);
   end Img;

   function Img (N : Long_Long_Integer) return String is
     (Trim (N'Image, Ada.Strings.Left));

   --  Engineering format: 1.234 MHz, 12.500 us
   function Eng (X : Float; Unit : String) return String is
   begin
      if X = 0.0 then
         return "0 " & Unit;
      elsif abs X >= 1.0E6 then
         return Img (X / 1.0E6) & " M" & Unit;
      elsif abs X >= 1.0E3 then
         return Img (X / 1.0E3) & " k" & Unit;
      elsif abs X >= 1.0 then
         return Img (X) & " " & Unit;
      elsif abs X >= 1.0E-3 then
         return Img (X * 1.0E3) & " m" & Unit;
      elsif abs X >= 1.0E-6 then
         return Img (X * 1.0E6) & " u" & Unit;
      else
         return Img (X * 1.0E9) & " n" & Unit;
      end if;
   end Eng;

   procedure Open_Analyzer (A : in out Analyzer) is
   begin
      Open (A, To_String (Firmware_Dir), Log'Unrestricted_Access);
   end Open_Analyzer;

   ------------------------------------------------------------------

   procedure Do_Info is
      A : Analyzer;
   begin
      Open_Analyzer (A);
      declare
         M : constant Model_Info := A.Model;
      begin
         Put_Line ("Model:        " & M.Name & " (bitstream "
                   & Trim (M.FPGA_Stem, Ada.Strings.Right) & ")");
         Put_Line ("Made:         " & A.Manufacture_Date);
         Put_Line ("Channels:    " & M.Channels'Image);
         Put_Line ("Max rate:     "
                   & Eng (Float (M.Max_Rate), "Hz"));
         Put_Line ("Memory:       "
                   & (if M.Memory_Gbit = 0 then "none (streaming only)"
                      else Trim (M.Memory_Gbit'Image, Ada.Strings.Left)
                           & " Gbit"));
         Put_Line ("Run state:    " & Hex16 (A.Run_State));
         Put_Line ("Pins:         " & Bits16 (A.Pin_State)
                   & "  (15..0)");
      end;
      A.Close;
   end Do_Info;

   procedure Do_Pins (Times : Positive) is
      A : Analyzer;
   begin
      Open_Analyzer (A);
      for I in 1 .. Times loop
         Put_Line (Bits16 (A.Pin_State) & "  " & Hex16 (A.Pin_State));
         if I < Times then
            delay 0.2;
         end if;
      end loop;
      A.Close;
   end Do_Pins;

   procedure Do_PWM (First : Positive) is
      A  : Analyzer;
      Ch : PWM_Channel;
   begin
      if Arg_Count < First + 1 then
         raise Usage_Error with "pwm 1|2 FREQ [DUTY] | off";
      end if;
      Ch := PWM_Channel'Value (To_String (Args (First)));
      Open_Analyzer (A);
      if To_String (Args (First + 1)) = "off" then
         A.Set_PWM (Ch, False);
         Put_Line ("PWM" & Ch'Image & " off");
      else
         declare
            Freq : constant Float :=
              Parse_Number (To_String (Args (First + 1)));
            Duty : constant Float :=
              (if Arg_Count >= First + 2
               then Parse_Number (To_String (Args (First + 2))) else 50.0);
         begin
            A.Set_PWM (Ch, True, Freq, Duty);
            Put_Line ("PWM" & Ch'Image & ": " & Eng (Freq, "Hz") & ", "
                      & Img (Duty, 1) & " %");
         end;
      end if;
      A.Close;
   end Do_PWM;

   --  Per channel: level, edges, frequency and the spread of periods
   --  (a steady signal with a wide spread points at lost data)
   procedure Summarise
     (Samples : Sample_Array; Rate : Float; Channels : Channel_Mask) is
   begin
      Put_Line ("Ch  high%   rising   freq           period min .. max");
      for Ch in Channel_Index loop
         declare
            Bit     : constant Sample := Shift_Left (1, Ch);
            High    : Natural := 0;
            Rising  : Natural := 0;
            Last_Up : Integer := -1;
            First_Up : Integer := -1;
            Min_P   : Natural := Natural'Last;
            Max_P   : Natural := 0;
         begin
            if (Channels and Bit) /= 0 then
               for I in Samples'Range loop
                  if (Samples (I) and Bit) /= 0 then
                     High := High + 1;
                     if I > Samples'First
                       and then (Samples (I - 1) and Bit) = 0
                     then
                        Rising := Rising + 1;
                        if Last_Up >= 0 then
                           Min_P := Natural'Min (Min_P, I - Last_Up);
                           Max_P := Natural'Max (Max_P, I - Last_Up);
                        else
                           First_Up := I;
                        end if;
                        Last_Up := I;
                     end if;
                  end if;
               end loop;
               Put (Head ("D" & Trim (Ch'Image, Ada.Strings.Left), 4));
               Put (Head (Img (100.0 * Float (High)
                               / Float (Samples'Length), 1), 8));
               Put (Head (Img (Long_Long_Integer (Rising)), 9));
               if Rising >= 2 then
                  Put (Head (Eng (Float (Rising - 1) * Rate
                                  / Float (Last_Up - First_Up), "Hz"), 15));
                  Put (Eng (Float (Min_P) / Rate, "s") & " .. "
                       & Eng (Float (Max_P) / Rate, "s"));
               end if;
               New_Line;
            end if;
         end;
      end loop;
   end Summarise;

   procedure Do_Capture (First : Positive) is
      Rate      : Float := 1.0E6;
      Count     : Natural := 100_000;
      Channels  : Channel_Mask := 16#00FF#;
      Threshold : Float := 1.6;
      Out_File  : Unbounded_String;
      PWM_Freq  : Float := 0.0;
      Streaming : Boolean := False;
      Trigger   : Trigger_Spec := No_Trigger;
      Pre       : Natural := 10;
      I         : Positive := First;

      function Next return String is
      begin
         if I + 1 > Arg_Count then
            raise Usage_Error with "missing value after "
              & To_String (Args (I));
         end if;
         I := I + 1;
         return To_String (Args (I));
      end Next;
   begin
      while I <= Arg_Count loop
         declare
            Opt : constant String := To_String (Args (I));
         begin
            if Opt = "-r" then
               Rate := Parse_Number (Next);
            elsif Opt = "-n" then
               Count := Natural (Parse_Number (Next));
            elsif Opt = "-c" then
               Channels := Parse_Channels (Next);
            elsif Opt = "-t" then
               Threshold := Parse_Number (Next);
            elsif Opt = "-o" then
               Out_File := To_Unbounded_String (Next);
            elsif Opt = "--pwm" then
               PWM_Freq := Parse_Number (Next);
            elsif Opt = "--stream" then
               Streaming := True;
            elsif Opt = "--trigger" then
               Trigger := Parse_Trigger (Next);
            elsif Opt = "--pre" then
               Pre := Natural'Min (100, Natural (Parse_Number (Next)));
            else
               raise Usage_Error with "unknown option " & Opt;
            end if;
         end;
         I := I + 1;
      end loop;
      if Channels = 0 or else Count = 0 then
         raise Usage_Error with "need at least one channel and sample";
      end if;

      declare
         A        : Analyzer;
         Samples  : Sample_Array_Access := new Sample_Array (0 .. Count - 1);
         Captured : Natural;
         Trig_At  : Integer := -1;
         Eff      : Unsigned_64;
         Started  : Time;
         Took     : Duration;
      begin
         Open_Analyzer (A);
         Eff := A.Effective_Rate (Unsigned_64 (Rate));
         if PWM_Freq > 0.0 then
            A.Set_PWM (1, True, PWM_Freq, 50.0);
            Put_Line ("PWM1: " & Eng (PWM_Freq, "Hz"));
         end if;
         Put_Line ("Capturing" & Count'Image & " samples of"
                   & Channel_Count (Channels)'Image & " channels at "
                   & Eng (Float (Eff), "Hz") & ", threshold "
                   & Img (Threshold, 2) & " V");
         Started := Clock;
         if Streaming or else A.Model.Memory_Gbit = 0 then
            A.Capture_Stream (Eff, Channels, Threshold, Samples.all,
                              Captured);
         else
            A.Capture_Buffer (Eff, Channels, Threshold, Samples.all,
                              Captured, Trig_At, Trigger, Pre);
         end if;
         Took := Clock - Started;
         Put_Line ("Got" & Captured'Image & " samples in "
                   & Img (Float (Took), 2) & " s"
                   & (if Trig_At >= 0
                      then ", trigger at sample" & Trig_At'Image
                      else ""));
         if PWM_Freq > 0.0 then
            A.Set_PWM (1, False);
         end if;
         A.Close;

         if Captured > 0 then
            Summarise (Samples (0 .. Captured - 1), Float (Eff), Channels);
            if Length (Out_File) > 0 then
               Kingst.VCD.Write (To_String (Out_File),
                                 Samples (0 .. Captured - 1), Eff, Channels);
               Put_Line ("Wrote " & To_String (Out_File));
            end if;
         end if;
         Free (Samples);
      end;
   end Do_Capture;

   procedure Usage is
   begin
      Put_Line ("usage: la-cli [-v] [-f FIRMWARE_DIR] COMMAND");
      Put_Line ("  info                       analyzer model and state");
      Put_Line ("  pins [N]                   input levels, N times");
      Put_Line ("  pwm 1|2 FREQ [DUTY] | off  drive a PWM output");
      Put_Line ("  capture [-r RATE] [-n SAMPLES] [-c 0-3,8] [-t VOLTS]");
      Put_Line ("          [-o FILE.vcd] [--pwm FREQ] [--stream]");
      Put_Line ("          [--trigger 0r,3h] [--pre PERCENT]");
   end Usage;

   Command_Pos : Positive := 1;

begin
   for I in 1 .. Argument_Count loop
      Args (I) := To_Unbounded_String (Argument (I));
   end loop;
   Arg_Count := Argument_Count;

   while Command_Pos <= Arg_Count loop
      if To_String (Args (Command_Pos)) = "-v" then
         Verbose := True;
      elsif To_String (Args (Command_Pos)) = "-f"
        and then Command_Pos < Arg_Count
      then
         Command_Pos := Command_Pos + 1;
         Firmware_Dir := Args (Command_Pos);
      else
         exit;
      end if;
      Command_Pos := Command_Pos + 1;
   end loop;

   if Command_Pos > Arg_Count then
      Usage;
      Set_Exit_Status (Failure);
      return;
   end if;

   declare
      Cmd : constant String := To_String (Args (Command_Pos));
   begin
      if Cmd = "info" then
         Do_Info;
      elsif Cmd = "pins" then
         Do_Pins (if Command_Pos < Arg_Count
                  then Positive'Value (To_String (Args (Command_Pos + 1)))
                  else 1);
      elsif Cmd = "pwm" then
         Do_PWM (Command_Pos + 1);
      elsif Cmd = "capture" then
         Do_Capture (Command_Pos + 1);
      else
         Usage;
         Set_Exit_Status (Failure);
      end if;
   end;
exception
   when E : Usage_Error =>
      Put_Line (Standard_Error, "la-cli: " & Exception_Message (E));
      Usage;
      Set_Exit_Status (Failure);
   when E : Kingst.Device_Error | Kingst.Firmware_Error =>
      Put_Line (Standard_Error, "la-cli: " & Exception_Message (E));
      Set_Exit_Status (Failure);
   when E : others =>
      Put_Line (Standard_Error, "la-cli: " & Exception_Name (E) & ": "
                & Exception_Message (E));
      Set_Exit_Status (Failure);
end La_Cli;
