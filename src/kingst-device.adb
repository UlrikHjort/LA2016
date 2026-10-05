-- ***************************************************************************
--                      Kingst - Analyzer Device Body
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
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Calendar;
with Ada.Exceptions;
with Interfaces.C;
with Kingst.RLE;
with Kingst.Stream;

package body Kingst.Device is

   Vendor_ID      : constant Unsigned_16 := 16#77A1#;
   --  The product string index the MCU firmware reports; before the
   --  firmware is loaded the analyzer reports none
   Firmware_Index : constant Unsigned_8 := 2;
   USB_Interface  : constant := 0;
   USB_Config     : constant := 1;

   EP_Bitstream   : constant Unsigned_8 := 2;
   EP_Capture     : constant Unsigned_8 := 6;

   --  Vendor requests handled by the FX2 MCU firmware
   CMD_FPGA_Enable : constant Unsigned_8 := 16#10#;
   CMD_FPGA_SPI    : constant Unsigned_8 := 16#20#;  --  FPGA registers
   CMD_Bulk_Start  : constant Unsigned_8 := 16#30#;
   CMD_Bulk_Reset  : constant Unsigned_8 := 16#38#;
   CMD_FPGA_Init   : constant Unsigned_8 := 16#50#;
   CMD_EEPROM      : constant Unsigned_8 := 16#A2#;

   --  The FX2 boot loader's own request: write to MCU memory
   CMD_FX2_RAM     : constant Unsigned_8 := 16#A0#;
   FX2_CPUCS       : constant Unsigned_16 := 16#E600#;

   --  FPGA registers (multi-byte ones are little endian)
   REG_Run        : constant Unsigned_16 := 16#00#;
   REG_PWM_Enable : constant Unsigned_16 := 16#02#;
   REG_Capt_Mode  : constant Unsigned_16 := 16#03#;
   REG_Pin_State  : constant Unsigned_16 := 16#04#;
   REG_Bulk       : constant Unsigned_16 := 16#08#;
   REG_Sampling   : constant Unsigned_16 := 16#10#;
   REG_Trigger    : constant Unsigned_16 := 16#20#;
   REG_Threshold  : constant Unsigned_16 := 16#68#;
   REG_PWM_1      : constant Unsigned_16 := 16#70#;
   REG_PWM_2      : constant Unsigned_16 := 16#78#;

   Run_Halt : constant Unsigned_8 := 16#00#;
   Run_Run  : constant Unsigned_8 := 16#03#;
   Capture_To_Memory : constant Unsigned_8 := 16#00#;
   Capture_Streaming : constant Unsigned_8 := 16#01#;

   PWM_Clock : constant Float := 200.0E6;

   --  Faster streams deliver nothing (found on an LA2016)
   Max_Stream_Rate : constant Unsigned_64 := 100_000_000;

   --  The analyzer wants the bitstream padded with zeroes to this size
   Bitstream_Padding : constant := 4096;

   Hex : constant String := "0123456789abcdef";

   ------------------------------------------------------------------
   --  Little-endian packing
   ------------------------------------------------------------------

   procedure Put
     (Buf : in out Byte_Array; Pos : in out Natural;
      Value : Unsigned_64; Bytes : Positive)
   is
      V : Unsigned_64 := Value;
   begin
      for I in 1 .. Bytes loop
         Buf (Pos) := Unsigned_8 (V and 16#FF#);
         V := Shift_Right (V, 8);
         Pos := Pos + 1;
         pragma Unreferenced (I);
      end loop;
   end Put;

   function Get16 (Buf : Byte_Array; Pos : Natural) return Unsigned_16 is
     (Unsigned_16 (Buf (Pos)) or Shift_Left (Unsigned_16 (Buf (Pos + 1)), 8));

   function Get32 (Buf : Byte_Array; Pos : Natural) return Unsigned_32 is
     (Unsigned_32 (Buf (Pos))
      or Shift_Left (Unsigned_32 (Buf (Pos + 1)), 8)
      or Shift_Left (Unsigned_32 (Buf (Pos + 2)), 16)
      or Shift_Left (Unsigned_32 (Buf (Pos + 3)), 24));

   ------------------------------------------------------------------
   --  Low-level access
   ------------------------------------------------------------------

   No_Data : constant Byte_Array (1 .. 0) := (others => 0);

   procedure Command (A : Analyzer; Request : Unsigned_8;
                      Value : Unsigned_16 := 0) is
   begin
      USB.Control_Out (A.H, Request, Value, 0, No_Data);
   end Command;

   procedure Write_Reg (A : Analyzer; Reg : Unsigned_16; Data : Byte_Array;
                        Index : Unsigned_16 := 0) is
   begin
      USB.Control_Out (A.H, CMD_FPGA_SPI, Reg, Index, Data);
   end Write_Reg;

   procedure Read_Reg (A : Analyzer; Reg : Unsigned_16;
                       Data : out Byte_Array) is
   begin
      USB.Control_In (A.H, CMD_FPGA_SPI, Reg, 0, Data);
   end Read_Reg;

   procedure Say (Log : Logger; Message : String) is
   begin
      if Log /= null then
         Log (Message);
      end if;
   end Say;

   ------------------------------------------------------------------
   --  Firmware files
   ------------------------------------------------------------------

   --  The directory above the one this program's file is in, "" if
   --  unknown: /usr/local for /usr/local/bin/logicbridge-server, the
   --  source tree for its bin/la-cli
   function Program_Prefix return String is
      use Interfaces.C;
      function Readlink
        (Path : char_array; Buf : in out char_array; Size : size_t)
         return long;
      pragma Import (C, Readlink, "readlink");
      Buf : char_array (1 .. 4096);
      N   : constant long := Readlink (To_C ("/proc/self/exe"), Buf, Buf'Length);
   begin
      if N <= 0 then
         return "";
      end if;
      return Ada.Directories.Containing_Directory
        (Ada.Directories.Containing_Directory
           (To_Ada (Buf (1 .. size_t (N)), Trim_Nul => False)));
   exception
      when others =>
         return "";
   end Program_Prefix;

   function Find_Firmware (Dir, Name : String) return String is
      package Env renames Ada.Environment_Variables;

      function Home return String is
        (if Env.Exists ("HOME") then Env.Value ("HOME") else "");

      Prefix : constant String := Program_Prefix;

      function Candidate (N : Positive) return String is
        (case N is
            when 1 => Dir,
            when 2 => (if Env.Exists ("KINGST_FIRMWARE_DIR")
                       then Env.Value ("KINGST_FIRMWARE_DIR") else ""),
            when 3 => "firmware",
            when 4 => (if Prefix = "" then "" else Prefix & "/firmware"),
            when 5 => Home & "/.local/share/logicbridge/firmware",
            when 6 => (if Prefix = "" then ""
                       else Prefix & "/share/logicbridge/firmware"),
            when 7 => Home & "/.local/share/sigrok-firmware",
            when 8 => "/usr/local/share/sigrok-firmware",
            when others => "/usr/share/sigrok-firmware");
   begin
      for N in 1 .. 9 loop
         declare
            Path : constant String := Candidate (N) & "/" & Name;
         begin
            if Candidate (N) /= "" and then Ada.Directories.Exists (Path)
            then
               return Path;
            end if;
         end;
      end loop;
      raise Firmware_Error with "cannot find " & Name
        & "; extract it from KingstVIS (see README.md)";
   end Find_Firmware;

   function Read_File (Path : String) return Byte_Array_Access is
      use Ada.Streams.Stream_IO;
      File   : File_Type;
      Size   : constant Natural := Natural (Ada.Directories.Size (Path));
      Result : constant Byte_Array_Access := new Byte_Array (0 .. Size - 1);
   begin
      Open (File, In_File, Path);
      Byte_Array'Read (Ada.Streams.Stream_IO.Stream (File), Result.all);
      Close (File);
      return Result;
   end Read_File;

   ------------------------------------------------------------------
   --  MCU firmware: the analyzer starts as a bare Cypress FX2 which
   --  takes its program over USB, then disconnects and comes back
   --  running it.
   ------------------------------------------------------------------

   procedure Upload_MCU_Firmware
     (Info : USB.Device_Info; Firmware_Dir : String; Log : Logger)
   is
      PID  : constant Unsigned_16 := Info.Descriptor.Product_ID;
      Name : constant String :=
        "kingst-la-"
        & Hex (Natural (Shift_Right (PID, 12) and 15) + 1)
        & Hex (Natural (Shift_Right (PID, 8) and 15) + 1)
        & Hex (Natural (Shift_Right (PID, 4) and 15) + 1)
        & Hex (Natural (PID and 15) + 1) & ".fw";
      Path : constant String := Find_Firmware (Firmware_Dir, Name);
      Code : Byte_Array_Access := Read_File (Path);
      H    : USB.Handle := USB.Open (Info.Bus, Info.Address);
      Pos  : Natural := 0;
   begin
      Say (Log, "Uploading MCU firmware " & Path);
      USB.Set_Configuration (H, USB_Config);
      --  Hold the 8051 in reset while its RAM is written
      USB.Control_Out (H, CMD_FX2_RAM, FX2_CPUCS, 0, (0 => 1), 1000);
      while Pos < Code'Length loop
         declare
            Last : constant Natural :=
              Natural'Min (Pos + 4096, Code'Length) - 1;
         begin
            USB.Control_Out (H, CMD_FX2_RAM, Unsigned_16 (Pos), 0,
                             Code (Pos .. Last), 1000);
            Pos := Last + 1;
         end;
      end loop;
      --  Let it run: it disconnects and re-enumerates
      USB.Control_Out (H, CMD_FX2_RAM, FX2_CPUCS, 0, (0 => 0), 1000);
      USB.Close (H);
      Free (Code);
   exception
      when others =>
         USB.Close (H);
         Free (Code);
         raise;
   end Upload_MCU_Firmware;

   --  The first analyzer on the bus; Found is False if there is none
   procedure Find_Analyzer
     (Info : out USB.Device_Info; Found : out Boolean)
   is
      All_Devices : constant USB.Device_Info_Array := USB.Find (Vendor_ID);
   begin
      Found := All_Devices'Length > 0;
      if Found then
         Info := All_Devices (All_Devices'First);
      end if;
   end Find_Analyzer;

   ------------------------------------------------------------------
   --  Model identification from the EEPROM
   ------------------------------------------------------------------

   procedure Identify (A : in out Analyzer; Log : Logger) is
      Date  : Byte_Array (0 .. 3);
      Magic : Byte_Array (0 .. 7);
      M1, M2 : Unsigned_8 := 0;

      function Complement (I : Natural) return Boolean is
        ((Magic (I) xor Magic (I + 1)) = 16#FF#);

      function BCD (B : Unsigned_8) return String is
        (Hex (Natural (Shift_Right (B, 4)) + 1)
         & Hex (Natural (B and 15) + 1));
   begin
      --  Manufacturing year and month in BCD, then both inverted
      USB.Control_In (A.H, CMD_EEPROM, 16#20#, 0, Date);
      if (Date (0) xor Date (2)) = 16#FF# and then
         (Date (1) xor Date (3)) = 16#FF#
      then
         A.Date := "20" & BCD (Date (0)) & "-" & BCD (Date (1));
      end if;

      --  Two copies of (magic, ~magic, magic2, ~magic2).  A copy whose
      --  four bytes all check out is preferred; on some analyzers only
      --  the backup copy carries magic2 (e.g. 0b f4 00 00 0b f4 10 ef).
      USB.Control_In (A.H, CMD_EEPROM, 16#08#, 0, Magic);
      if Complement (0) and then Complement (2) then
         M1 := Magic (0);
         M2 := Magic (2);
      elsif Complement (4) and then Complement (6) then
         M1 := Magic (4);
         M2 := Magic (6);
      elsif Complement (0) then
         M1 := Magic (0);
      elsif Complement (4) then
         M1 := Magic (4);
      else
         raise Device_Error with "no consistent model magic in EEPROM";
      end if;

      A.Model_Idx := Find_Model (M1, M2);
      if A.Model_Idx = 0 then
         raise Device_Error with "unknown model, magic" & M1'Image
           & M2'Image;
      end if;
      Say (Log, "Model " & Models (A.Model_Idx).Name & " (magic"
           & M1'Image & ")");
   end Identify;

   ------------------------------------------------------------------
   --  FPGA bitstream
   ------------------------------------------------------------------

   --  Whether the FPGA already runs a bitstream that answers sensibly,
   --  so that the 0.6 s upload can be skipped
   function Bitstream_Loaded (A : Analyzer) return Boolean is
      Init  : Byte_Array (0 .. 0);
      State : Byte_Array (0 .. 1);
      PWM   : Byte_Array (0 .. 0);
      Run   : Unsigned_16;
   begin
      USB.Control_In (A.H, CMD_FPGA_Init, 0, 0, Init);
      if Init (0) /= 0 then
         return False;
      end if;
      Read_Reg (A, REG_Run, State);
      Run := Get16 (State, 0);
      if Run /= 0 and then
        ((Run and 3) /= 1 or else (Run and not 16#F#) /= 16#85E0#)
      then
         return False;
      end if;
      Read_Reg (A, REG_PWM_Enable, PWM);
      return (PWM (0) and 3) = 0;
   exception
      when USB.USB_Error =>
         return False;
   end Bitstream_Loaded;

   procedure Upload_Bitstream
     (A : Analyzer; Firmware_Dir : String; Log : Logger)
   is
      Stem : constant String :=
        Ada.Strings.Fixed.Trim (Models (A.Model_Idx).FPGA_Stem,
                                Ada.Strings.Right);
      Path : constant String :=
        Find_Firmware (Firmware_Dir, "kingst-" & Stem & "-fpga.bitstream");
      Bits : Byte_Array_Access := Read_File (Path);
      Padded : constant Natural :=
        (Bits'Length + Bitstream_Padding - 1)
        / Bitstream_Padding * Bitstream_Padding;
      Size : Byte_Array (0 .. 3);
      Pos  : Natural := 0;
   begin
      Say (Log, "Uploading FPGA bitstream " & Path);
      Put (Size, Pos, Unsigned_64 (Bits'Length), 4);
      USB.Control_Out (A.H, CMD_FPGA_Init, 0, 0, Size);

      Pos := 0;
      while Pos < Padded loop
         declare
            Block : Byte_Array (0 .. Bitstream_Padding - 1) :=
              (others => 0);
            N : constant Natural :=
              Natural'Max (0, Natural'Min (Bitstream_Padding,
                                           Bits'Length - Pos));
         begin
            if N > 0 then
               Block (0 .. N - 1) := Bits (Pos .. Pos + N - 1);
            end if;
            USB.Bulk_Out (A.H, EP_Bitstream, Block, 1000);
            Pos := Pos + Bitstream_Padding;
         end;
      end loop;
      Free (Bits);
   exception
      when others =>
         Free (Bits);
         raise;
   end Upload_Bitstream;

   procedure Enable_Bitstream (A : Analyzer) is
      Response : Byte_Array (0 .. 0);
   begin
      USB.Control_In (A.H, CMD_FPGA_Init, 0, 0, Response);
      if Response (0) /= 0 then
         raise Device_Error with "FPGA did not accept the bitstream";
      end if;
      delay 0.03;
      Command (A, CMD_FPGA_Enable, 1);
      delay 0.04;
   end Enable_Bitstream;

   ------------------------------------------------------------------
   --  Open and close
   ------------------------------------------------------------------

   procedure Open
     (A            : in out Analyzer;
      Firmware_Dir : String := "";
      Log          : Logger := null)
   is
      Info  : USB.Device_Info;
      Found : Boolean;
   begin
      Find_Analyzer (Info, Found);
      if not Found then
         raise Device_Error with "no Kingst analyzer found on USB";
      end if;

      if Info.Descriptor.Product_Index /= Firmware_Index then
         Upload_MCU_Firmware (Info, Firmware_Dir, Log);
         --  Give the old incarnation time to vanish, then wait for the
         --  new one
         delay 1.8;
         for Attempt in 1 .. 20 loop
            Find_Analyzer (Info, Found);
            exit when Found
              and then Info.Descriptor.Product_Index = Firmware_Index;
            delay 0.2;
            pragma Unreferenced (Attempt);
         end loop;
         if not Found or else Info.Descriptor.Product_Index /= Firmware_Index
         then
            raise Device_Error with "analyzer did not come back after "
              & "the firmware upload";
         end if;
         Say (Log, "MCU firmware running");
      end if;

      A.H := USB.Open (Info.Bus, Info.Address);
      begin
         USB.Claim_Interface (A.H, USB_Interface);
      exception
         when USB.USB_Error =>
            USB.Close (A.H);
            raise Device_Error with
              "cannot claim the analyzer; is another program using it?";
      end;
      A.Open_Flag := True;

      Identify (A, Log);
      if Bitstream_Loaded (A) then
         Say (Log, "FPGA bitstream already loaded");
      else
         Upload_Bitstream (A, Firmware_Dir, Log);
      end if;
      Enable_Bitstream (A);

      if (Run_State (A) and 16#FFF0#) /= 16#85E0# then
         Say (Log, "Warning: unexpected run state");
      end if;
      Command (A, CMD_Bulk_Reset);
   exception
      when others =>
         Close (A);
         raise;
   end Open;

   procedure Close (A : in out Analyzer) is
   begin
      if A.Open_Flag then
         USB.Release_Interface (A.H, USB_Interface);
      end if;
      USB.Close (A.H);
      A.Open_Flag := False;
   end Close;

   function Is_Open (A : Analyzer) return Boolean is (A.Open_Flag);

   function Model (A : Analyzer) return Model_Info is
     (Models (A.Model_Idx));

   function Manufacture_Date (A : Analyzer) return String is
     (Ada.Strings.Fixed.Trim (A.Date, Ada.Strings.Both));

   function Run_State (A : Analyzer) return Unsigned_16 is
      Buf : Byte_Array (0 .. 1);
   begin
      Read_Reg (A, REG_Run, Buf);
      return Get16 (Buf, 0);
   end Run_State;

   function Pin_State (A : Analyzer) return Channel_Mask is
      Buf : Byte_Array (0 .. 1);
   begin
      Read_Reg (A, REG_Pin_State, Buf);
      return Get16 (Buf, 0);
   end Pin_State;

   ------------------------------------------------------------------
   --  Threshold and PWM
   ------------------------------------------------------------------

   procedure Set_Threshold (A : in out Analyzer; Volts : Float) is
      --  Two PWM signals feed a DAC whose output biases the inputs
      --  against the FPGA's fixed threshold.  The formulas come from
      --  the sigrok project's study of the schematic.
      V : constant Float := Float'Max (-4.0, Float'Min (4.0, Volts));
      R79, R56 : Integer;
      Buf : Byte_Array (0 .. 3);
      Pos : Natural := 0;
   begin
      if V >= 2.9 then
         R79 := 0;
         R56 := Integer (Float'Truncation (302.0 * V - 363.0));
      elsif V > -0.4 then
         R79 := 16#00F2#;
         R56 := Integer (Float'Truncation (302.0 * V + 121.0));
      else
         R79 := 16#02D7#;
         R56 := Integer (Float'Truncation (302.0 * V + 1090.0));
      end if;
      R56 := Integer'Max (10, Integer'Min (1100, R56));
      Put (Buf, Pos, Unsigned_64 (R56), 2);
      Put (Buf, Pos, Unsigned_64 (R79), 2);
      Write_Reg (A, REG_Threshold, Buf);
   end Set_Threshold;

   procedure Set_PWM
     (A            : in out Analyzer;
      Channel      : PWM_Channel;
      Enabled      : Boolean;
      Frequency_Hz : Float := 1_000.0;
      Duty_Percent : Float := 50.0)
   is
      function Enable_Bits return Byte_Array is
         Bits : Unsigned_8 := 0;
      begin
         for Ch in PWM_Channel loop
            if A.PWM_On (Ch) then
               Bits := Bits or Shift_Left (1, Ch - 1);
            end if;
         end loop;
         return (0 => Bits);
      end Enable_Bits;

      Freq   : constant Float := Float'Max (1.0, Float'Min (20.0E6,
                                                          Frequency_Hz));
      Duty   : constant Float := Float'Max (0.0, Float'Min (100.0,
                                                          Duty_Percent));
      Period : constant Unsigned_64 :=
        Unsigned_64 (Float'Truncation (PWM_Clock / Freq));
      High   : constant Unsigned_64 :=
        Unsigned_64 (Float'Truncation (Float (Period) * Duty / 100.0 + 0.5));
      Buf    : Byte_Array (0 .. 7);
      Pos    : Natural := 0;
   begin
      --  Switch the channel off while its parameters change
      A.PWM_On (Channel) := False;
      Write_Reg (A, REG_PWM_Enable, Enable_Bits);
      if not Enabled then
         return;
      end if;

      Put (Buf, Pos, Period, 4);
      Put (Buf, Pos, High, 4);
      Write_Reg (A, (if Channel = 1 then REG_PWM_1 else REG_PWM_2), Buf);

      A.PWM_On (Channel) := True;
      Write_Reg (A, REG_PWM_Enable, Enable_Bits);
   end Set_PWM;

   ------------------------------------------------------------------
   --  Capture
   ------------------------------------------------------------------

   function Base_Clock (A : Analyzer) return Unsigned_64 is
      M : Model_Info renames Models (A.Model_Idx);
   begin
      return (if M.Base_Clock /= 0 then M.Base_Clock else M.Max_Rate);
   end Base_Clock;

   function Divider (A : Analyzer; Rate_Hz : Unsigned_64) return Unsigned_64
   is
      Rate : constant Unsigned_64 := Unsigned_64'Max (1, Rate_Hz);
   begin
      return Unsigned_64'Max (1, Unsigned_64'Min (65_535,
                                                  Base_Clock (A) / Rate));
   end Divider;

   function Effective_Rate
     (A : Analyzer; Rate_Hz : Unsigned_64) return Unsigned_64 is
     (Unsigned_64'Min (Models (A.Model_Idx).Max_Rate,
                       Base_Clock (A) / Divider (A, Rate_Hz)));

   --  Empty the analyzer's stream buffer before a stream of Channels.
   --  Whatever it sampled after the last read of a stream stays in a
   --  buffer inside the analyzer (tens of kilobytes), survives a halt and
   --  a bulk reset, and would come out first when the next stream starts;
   --  so would the words it was still filling, one per channel of that
   --  stream, which shift the order of the channels if they were others.
   --  A slow run of the same channels pushes all that out, and leaves
   --  behind only whole rounds of these channels, which the decoder skips.
   --
   --  A stream of a single channel leaves something behind that shifts
   --  the next stream by a word or two, whatever comes after it; so no
   --  stream here is of one channel (see Capture_Stream), and to undo one
   --  made by other software the flush starts with a moment of two.
   procedure Flush_Stream
     (A : Analyzer; Buffer : in out Byte_Array; Channels : Channel_Mask)
   is
      --  Stream Mask at the base clock / Divider, reading into Buffer's
      --  first Size bytes until a read gets nothing (or Size is reached)
      procedure Run
        (Mask : Channel_Mask; Divider : Unsigned_64; Size : Positive;
         Until_Quiet : Boolean)
      is
         T   : Byte_Array (0 .. 15) := (others => 0);
         C   : Byte_Array (0 .. 15);
         P   : Natural := 0;
         Got : Natural;
      begin
         Put (T, P, Unsigned_64 (Mask), 4);
         Write_Reg (A, REG_Trigger, T, Index => 16);
         P := 0;
         Put (C, P, 16#FF_FFFF_FFFF#, 5);
         Put (C, P, 0, 5);
         Put (C, P, 1, 3);
         Put (C, P, Divider, 2);
         Put (C, P, 0, 1);
         Write_Reg (A, REG_Sampling, C);
         Command (A, CMD_Bulk_Reset);
         Write_Reg (A, REG_Run, (0 => Run_Run));
         Command (A, CMD_Bulk_Start);
         for Attempt in 1 .. 1000 loop
            USB.Bulk_In (A.H, EP_Capture,
                         Buffer (Buffer'First .. Buffer'First + Size - 1),
                         Got, 100);
            exit when Got = 0 or else not Until_Quiet;
            pragma Unreferenced (Attempt);
         end loop;
         Write_Reg (A, REG_Run, (0 => Run_Halt));
      end Run;
   begin
      Write_Reg (A, REG_Capt_Mode, (0 => Capture_Streaming));
      Run (Channels, 16#FFFF#, Buffer'Length, Until_Quiet => True);
   end Flush_Stream;

   procedure Run_Stream
     (A         : in out Analyzer;
      Rate_Hz   : Unsigned_64;
      Channels  : Channel_Mask;
      Threshold : Float;
      Output    : out Sample_Array;
      Captured  : out Natural;
      Progress  : Progress_Callback := null;
      Stop      : Stop_Callback := null;
      Consume   : Chunk_Callback := null;
      Total     : access Long_Long_Integer := null)
   is
      --  With Consume, the stream has no end: each piece goes there, and
      --  Output is not used

      --  The analyzer streams without pause, and stops for good if its
      --  buffer overflows: so a reader task keeps a USB read going all the
      --  time, into a pool of buffers, while this one decodes
      Chunk_Size : constant := 256 * 1024;   --  a multiple of 512
      Pool_Size  : constant := 16;
      Max_Idle   : constant := 6;            --  x 500 ms without data

      --  Never one channel (see Flush_Stream): a neighbour comes along,
      --  and is taken out of the samples again
      Streamed : constant Channel_Mask :=
        (if Channel_Count (Channels) > 1 then Channels
         elsif Channels = 16#8000# then Channels or 16#4000#
         else Channels or Shift_Left (Channels, 1));

      Endless : constant Boolean := Consume /= null;
      Wanted  : constant Natural := Output'Length;
      Needed  : constant Natural :=
        (if Endless then Natural'Last
         else Kingst.Stream.Bytes_For (Wanted, Streamed));
      --  A piece of 256 KB holds at most 4 samples a byte (2 channels)
      Piece   : Sample_Array_Access;
      Pieces  : Long_Long_Integer := 0;
      Decoder : Kingst.Stream.Decoder;
      Trigger : Byte_Array (0 .. 15) := (others => 0);
      Config  : Byte_Array (0 .. 15);
      Pos     : Natural := 0;

      subtype Slot is Positive range 1 .. Pool_Size;
      Pool : array (Slot) of Byte_Array_Access;
      Size : array (Slot) of Natural := (others => 0);

      type Slot_List is array (1 .. Pool_Size) of Slot;

      --  Slots between the reader and the decoder: Filled holds data in
      --  order, Free is empty; Done once the reader has finished
      protected Queue is
         entry Take_Free (S : out Slot);
         procedure Put_Free (S : Slot);
         procedure Put_Filled (S : Slot);
         entry Take_Filled (S : out Slot; Finished : out Boolean);
         procedure Finish (Error : String := "");
         function Failure return String;
      private
         Free   : Slot_List;
         Free_N : Natural := 0;
         Full   : Slot_List;
         Head   : Natural := 1;
         Full_N : Natural := 0;
         Done   : Boolean := False;
         Why    : String (1 .. 200) := (others => ' ');
         Why_N  : Natural := 0;
      end Queue;

      protected body Queue is
         entry Take_Free (S : out Slot) when Free_N > 0 or else Done is
         begin
            if Free_N > 0 then
               S := Free (Free_N);
               Free_N := Free_N - 1;
            else
               S := Slot'First;   --  finished: the reader stops anyway
            end if;
         end Take_Free;

         procedure Put_Free (S : Slot) is
         begin
            Free_N := Free_N + 1;
            Free (Free_N) := S;
         end Put_Free;

         procedure Put_Filled (S : Slot) is
         begin
            Full ((Head + Full_N - 1) mod Pool_Size + 1) := S;
            Full_N := Full_N + 1;
         end Put_Filled;

         entry Take_Filled (S : out Slot; Finished : out Boolean)
           when Full_N > 0 or else Done
         is
         begin
            Finished := Full_N = 0;
            S := Slot'First;
            if not Finished then
               S := Full (Head);
               Head := Head mod Pool_Size + 1;
               Full_N := Full_N - 1;
            end if;
         end Take_Filled;

         procedure Finish (Error : String := "") is
         begin
            Done := True;
            if Error /= "" and then Why_N = 0 then
               Why_N := Natural'Min (Why'Length, Error'Length);
               Why (1 .. Why_N) := Error (Error'First .. Error'First + Why_N - 1);
            end if;
         end Finish;

         function Failure return String is (Why (1 .. Why_N));
      end Queue;

      --  Set by the decoder when it has all it wants
      protected Stop_Flag is
         procedure Set;
         function Is_Set return Boolean;
      private
         Flag : Boolean := False;
      end Stop_Flag;

      protected body Stop_Flag is
         procedure Set is
         begin
            Flag := True;
         end Set;
         function Is_Set return Boolean is (Flag);
      end Stop_Flag;

      task Reader is
         entry Start;
      end Reader;

      task body Reader is
         S    : Slot;
         Got  : Natural := 0;
         Idle : Natural := 0;
      begin
         accept Start;
         loop
            exit when Got >= Needed or else Idle >= Max_Idle
              or else Stop_Flag.Is_Set;
            Queue.Take_Free (S);
            exit when Stop_Flag.Is_Set;
            USB.Bulk_In (A.H, EP_Capture, Pool (S).all, Size (S), 500);
            if Size (S) = 0 then
               Idle := Idle + 1;
               Queue.Put_Free (S);
            else
               Idle := 0;
               if not Endless then
                  Got := Got + Size (S);
               end if;
               --  Halt as soon as all is here: what the analyzer samples
               --  after that only stays in its buffer
               if Got >= Needed then
                  Write_Reg (A, REG_Run, (0 => Run_Halt));
               end if;
               Queue.Put_Filled (S);
            end if;
         end loop;
         if Got < Needed then
            Write_Reg (A, REG_Run, (0 => Run_Halt));
         end if;
         Queue.Finish;
      exception
         when E : others =>
            Queue.Finish (Ada.Exceptions.Exception_Message (E));
      end Reader;

      S        : Slot;
      Finished : Boolean;
   begin
      Captured := 0;
      Output := (others => 0);
      for I in Pool'Range loop
         Pool (I) := new Byte_Array (0 .. Chunk_Size - 1);
         Queue.Put_Free (I);
      end loop;

      begin
         Flush_Stream (A, Pool (1).all, Streamed);

         Set_Threshold (A, Threshold);
         Write_Reg (A, REG_Capt_Mode, (0 => Capture_Streaming));

         --  Enabled channels; the trigger fields stay zero, as streaming
         --  has no hardware trigger
         Put (Trigger, Pos, Unsigned_64 (Streamed), 4);
         Write_Reg (A, REG_Trigger, Trigger, Index => 16);

         --  Sample count (40 bit), pre-trigger samples (40 bit),
         --  pre-trigger memory / 256 (24 bit), divider (16 bit), 0
         Pos := 0;
         Put (Config, Pos,
              (if Endless then 2**40 - 16
               else Unsigned_64 ((Wanted + 15) / 16 * 16)), 5);
         Put (Config, Pos, 0, 5);
         Put (Config, Pos, 1, 3);
         Put (Config, Pos, Divider (A, Rate_Hz), 2);
         Put (Config, Pos, 0, 1);
         Write_Reg (A, REG_Sampling, Config);

         Kingst.Stream.Start (Decoder, Streamed, Skip_Rounds => 1);
         Command (A, CMD_Bulk_Reset);

         --  Reading must follow the start closely, or the stream stalls
         Write_Reg (A, REG_Run, (0 => Run_Run));
         Command (A, CMD_Bulk_Start);
      exception
         when others =>
            Stop_Flag.Set;
            Queue.Finish;
            Reader.Start;
            raise;
      end;
      Reader.Start;

      if Endless then
         Piece := new Sample_Array (0 .. 4 * Chunk_Size + 63);
      end if;
      loop
         Queue.Take_Filled (S, Finished);
         exit when Finished;
         if Endless then
            declare
               Filled : Natural := 0;
            begin
               Kingst.Stream.Feed (Decoder, Pool (S) (0 .. Size (S) - 1),
                                   Piece.all, Filled);
               Queue.Put_Free (S);
               if Streamed /= Channels then
                  for I in 0 .. Filled - 1 loop
                     Piece (I) := Piece (I) and Channels;
                  end loop;
               end if;
               if not Stop_Flag.Is_Set then
                  Consume (Piece (0 .. Filled - 1));
                  Pieces := Pieces + Long_Long_Integer (Filled);
               end if;
            end;
            if Stop.all then
               Stop_Flag.Set;
            end if;
            goto Next;
         end if;
         Kingst.Stream.Feed (Decoder, Pool (S) (0 .. Size (S) - 1),
                             Output, Captured);
         Queue.Put_Free (S);
         if Progress /= null then
            Progress (Captured);
         end if;
         if Captured >= Wanted or else (Stop /= null and then Stop.all) then
            Stop_Flag.Set;
         end if;
         <<Next>>
      end loop;
      if Endless then
         Free (Piece);
         Total.all := Pieces;
      end if;

      for B of Pool loop
         Free (B);
      end loop;
      if Streamed /= Channels and then not Endless then
         for I in Output'First .. Output'First + Captured - 1 loop
            Output (I) := Output (I) and Channels;
         end loop;
      end if;
      if Queue.Failure /= "" then
         raise USB.USB_Error with Queue.Failure;
      end if;
   end Run_Stream;

   --  Checks first: Run_Stream has a task, which must have started before
   --  Run_Stream can end, even by an exception
   procedure Capture_Stream
     (A         : in out Analyzer;
      Rate_Hz   : Unsigned_64;
      Channels  : Channel_Mask;
      Threshold : Float;
      Output    : out Sample_Array;
      Captured  : out Natural;
      Progress  : Progress_Callback := null;
      Stop      : Stop_Callback := null) is
   begin
      if Effective_Rate (A, Rate_Hz) > Max_Stream_Rate then
         raise Device_Error with "streaming works up to 100 MHz; capture "
           & "into the analyzer's memory for faster rates";
      end if;
      Run_Stream (A, Rate_Hz, Channels, Threshold, Output, Captured,
                  Progress, Stop);
   end Capture_Stream;

   procedure Stream_Chunks
     (A         : in out Analyzer;
      Rate_Hz   : Unsigned_64;
      Channels  : Channel_Mask;
      Threshold : Float;
      Consume   : not null Chunk_Callback;
      Stop      : not null Stop_Callback;
      Captured  : out Long_Long_Integer)
   is
      None  : Sample_Array (1 .. 0);
      Count : Natural;
      Total : aliased Long_Long_Integer := 0;
   begin
      if Effective_Rate (A, Rate_Hz) > Max_Stream_Rate then
         raise Device_Error with "streaming works up to 100 MHz; capture "
           & "into the analyzer's memory for faster rates";
      end if;
      Run_Stream (A, Rate_Hz, Channels, Threshold, None, Count, null, Stop,
                  Consume, Total'Access);
      Captured := Total;
   end Stream_Chunks;

   function Is_Valid (Trigger : Trigger_Spec) return Boolean is
      Edges : Natural := 0;
   begin
      for C of Trigger loop
         if C in Rising | Falling then
            Edges := Edges + 1;
         end if;
      end loop;
      return Edges <= 1;
   end Is_Valid;

   function Value (Text : String) return Trigger_Spec is
      T     : Trigger_Spec := No_Trigger;
      First : Natural := Text'First;
   begin
      while First <= Text'Last loop
         declare
            Comma : constant Natural :=
              Ada.Strings.Fixed.Index (Text (First .. Text'Last), ",");
            Last  : constant Natural :=
              (if Comma = 0 then Text'Last else Comma - 1);
            Ch    : constant Channel_Index :=
              Channel_Index'Value (Text (First .. Last - 1));
         begin
            T (Ch) := (case Text (Last) is
                          when 'r' => Rising,
                          when 'f' => Falling,
                          when 'h' => High,
                          when 'l' => Low,
                          when others => raise Constraint_Error with
                            "trigger condition must be r, f, h or l");
            First := Last + 2;
         end;
      end loop;
      if not Is_Valid (T) then
         raise Constraint_Error with "at most one edge in a trigger";
      end if;
      return T;
   end Value;

   function Image (Trigger : Trigger_Spec) return String is
      Letter : constant array (Trigger_Condition) of Character :=
        (Dont_Care => ' ', Low => 'l', High => 'h', Rising => 'r',
         Falling => 'f');

      --  Conditions of channels From .. 15
      function Rest (From : Channel_Index) return String is
         Tail : constant String :=
           (if From < Channel_Index'Last then Rest (From + 1) else "");
      begin
         if Trigger (From) = Dont_Care then
            return Tail;
         end if;
         return Ada.Strings.Fixed.Trim (From'Image, Ada.Strings.Left)
           & Letter (Trigger (From))
           & (if Tail = "" then "" else "," & Tail);
      end Rest;
   begin
      return Rest (0);
   end Image;

   function To_Matcher (Condition : Trigger_Spec) return Matcher is
      M : Matcher;
   begin
      for Ch in Channel_Index loop
         declare
            Bit : constant Channel_Mask := Shift_Left (1, Ch);
         begin
            case Condition (Ch) is
               when Dont_Care => null;
               when Low       => M.Level_Mask := M.Level_Mask or Bit;
               when High      => M.Level_Mask := M.Level_Mask or Bit;
                                 M.Level_Value := M.Level_Value or Bit;
               when Falling   => M.Edge_Bit := Bit;
               when Rising    => M.Edge_Bit := Bit;
                                 M.Edge_Value := Bit;
            end case;
         end;
      end loop;
      return M;
   end To_Matcher;

   function Is_Empty (M : Matcher) return Boolean is
     (M.Level_Mask = 0 and then M.Edge_Bit = 0);

   function Matches (M : Matcher; Before, Now : Sample) return Boolean is
     ((Now and M.Level_Mask) = M.Level_Value
      and then (M.Edge_Bit = 0
                or else ((Now and M.Edge_Bit) = M.Edge_Value
                         and then (Before and M.Edge_Bit) /= M.Edge_Value)));

   function Find
     (Condition : Trigger_Spec;
      Samples   : Sample_Array;
      From      : Natural;
      Last      : Natural) return Integer
   is
      M : constant Matcher := To_Matcher (Condition);
   begin
      if Is_Empty (M) then
         return -1;
      end if;
      for I in From + 1 .. Last loop
         if Matches (M, Samples (I - 1), Samples (I)) then
            return I;
         end if;
      end loop;
      return -1;
   end Find;

   procedure Capture_Buffer
     (A              : in out Analyzer;
      Rate_Hz        : Unsigned_64;
      Channels       : Channel_Mask;
      Threshold      : Float;
      Output         : out Sample_Array;
      Captured       : out Natural;
      Trigger_Sample : out Integer;
      Trigger        : Trigger_Spec := No_Trigger;
      Pre_Percent    : Natural := 10;
      Timeout        : Duration := 10.0;
      Stop           : Stop_Callback := null)
   is
      use type Ada.Calendar.Time;

      Chunk_Size : constant := 512 * 1024;
      Idle_Bit   : constant Unsigned_16 := 1;
      Trig_Bit   : constant Unsigned_16 := 4;

      Wanted     : constant Unsigned_64 := Unsigned_64 (Output'Length);
      Memory     : constant Unsigned_64 :=
        Unsigned_64 (Models (A.Model_Idx).Memory_Gbit) * 2**30 / 8;
      Triggering : Channel_Mask := 0;   --  channels in the condition
      Level      : Channel_Mask := 0;   --  level (not edge) conditions
      High_Fall  : Channel_Mask := 0;   --  high level or falling edge
      Pre_Samples, Pre_Memory : Unsigned_64 := 0;
      Buf        : Byte_Array (0 .. 15) := (others => 0);
      Info       : Byte_Array (0 .. 11);
      Pos        : Natural := 0;
      --  The timeout is for the trigger: the samples take their own time
      Deadline   : constant Ada.Calendar.Time := Ada.Calendar.Clock + Timeout
        + Duration (Float (Output'Length) / Float (Rate_Hz));
      Buffer     : Byte_Array_Access;
      Decoder    : Kingst.RLE.Decoder;
      Triggered  : Boolean := True;
   begin
      Captured := 0;
      Trigger_Sample := -1;
      Output := (others => 0);

      for Ch in Channel_Index loop
         declare
            Bit : constant Channel_Mask := Shift_Left (1, Ch);
         begin
            case Trigger (Ch) is
               when Dont_Care => null;
               when Low       => Level := Level or Bit;
               when High      => Level := Level or Bit;
                                 High_Fall := High_Fall or Bit;
               when Rising    => null;
               when Falling   => High_Fall := High_Fall or Bit;
            end case;
            if Trigger (Ch) /= Dont_Care then
               Triggering := Triggering or Bit;
            end if;
         end;
      end loop;

      Set_Threshold (A, Threshold);
      Write_Reg (A, REG_Capt_Mode, (0 => Capture_To_Memory));

      Put (Buf, Pos, Unsigned_64 (Channels), 4);
      Put (Buf, Pos, Unsigned_64 (Triggering), 4);
      Put (Buf, Pos, Unsigned_64 (Level), 4);
      Put (Buf, Pos, Unsigned_64 (High_Fall), 4);
      Write_Reg (A, REG_Trigger, Buf, Index => 16);

      --  Without a trigger the capture starts at once and "pre-trigger"
      --  means nothing.  The memory limit keeps fast-changing (poorly
      --  compressing) signals from filling memory before the trigger.
      if Triggering /= 0 then
         Pre_Samples := Wanted * Unsigned_64 (Pre_Percent) / 100;
         Pre_Memory := Memory * Unsigned_64 (Pre_Percent) / 100;
      end if;
      Pre_Memory := Unsigned_64'Max (16#100#, Pre_Memory);

      Pos := 0;
      Put (Buf, Pos, Wanted, 5);
      Put (Buf, Pos, Pre_Samples, 5);
      Put (Buf, Pos, Shift_Right (Pre_Memory, 8), 3);
      Put (Buf, Pos, Divider (A, Rate_Hz), 2);
      Put (Buf, Pos, 0, 1);
      Write_Reg (A, REG_Sampling, Buf);

      Write_Reg (A, REG_Run, (0 => Run_Run));
      delay 0.01;

      --  Wait for the analyzer to fill the memory and go idle
      while (Run_State (A) and Idle_Bit) = 0 loop
         if Ada.Calendar.Clock > Deadline
           or else (Stop /= null and then Stop.all)
         then
            --  Halting early still leaves what was captured readable
            Triggered := (Run_State (A) and Trig_Bit) /= 0;
            Write_Reg (A, REG_Run, (0 => Run_Halt));
            delay 0.01;
            exit;
         end if;
         delay 0.02;
      end loop;

      --  Where the capture sits in memory: packets in all, packets
      --  before the trigger, and the byte address after the last one
      Read_Reg (A, REG_Sampling, Info);
      declare
         Packets   : constant Unsigned_32 := Get32 (Info, 0);
         Before    : constant Unsigned_32 := Get32 (Info, 4);
         Write_Pos : constant Unsigned_32 := Get32 (Info, 8);
         Bytes     : constant Unsigned_32 :=
           Packets / Kingst.RLE.Packets_Per_Transfer
           * Kingst.RLE.Transfer_Size;
         Read_Pos  : constant Unsigned_32 := Write_Pos - Bytes;
         Remaining : Natural := Natural (Bytes);
         Got       : Natural;
         Idle      : Natural := 0;
      begin
         Kingst.RLE.Start
           (Decoder,
            (if Triggering /= 0 and then Triggered then Integer (Before)
             else -1));
         if Bytes = 0 then
            return;
         end if;

         Command (A, CMD_Bulk_Reset);
         Pos := 0;
         Put (Buf, Pos, Unsigned_64 (Read_Pos), 4);
         Put (Buf, Pos, Unsigned_64 (Bytes), 4);
         Write_Reg (A, REG_Bulk, Buf (0 .. 7));
         Command (A, CMD_Bulk_Start);

         Buffer := new Byte_Array (0 .. Chunk_Size - 1);
         while Remaining > 0 and then Idle < 4 loop
            declare
               Size : constant Natural :=
                 Natural'Min (Chunk_Size, (Remaining + 511) / 512 * 512);
            begin
               USB.Bulk_In (A.H, EP_Capture, Buffer (0 .. Size - 1), Got,
                            500);
            end;
            Got := Natural'Min (Got, Remaining);
            if Got = 0 then
               Idle := Idle + 1;
            else
               Idle := 0;
               Kingst.RLE.Feed (Decoder, Buffer (0 .. Got - 1),
                                Output, Captured);
               Remaining := Remaining - Got;
            end if;
         end loop;
         Free (Buffer);
         Trigger_Sample := Kingst.RLE.Trigger_Sample (Decoder);
         if Trigger_Sample >= Captured then
            Trigger_Sample := -1;
         end if;
      end;
   exception
      when others =>
         Free (Buffer);
         begin
            Write_Reg (A, REG_Run, (0 => Run_Halt));
         exception
            when others => null;
         end;
         raise;
   end Capture_Buffer;

end Kingst.Device;
