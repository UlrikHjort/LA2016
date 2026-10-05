-- ***************************************************************************
--                      Kingst - Analyzer Device Specification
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

--  Opening a Kingst analyzer and talking to it: loading its MCU
--  firmware and FPGA bitstream, identifying the model, and the FPGA
--  registers for the input threshold, the PWM outputs and capturing.
--  docs/PROTOCOL.md describes the protocol.
--
--  The firmware files are Kingst's and are not distributed with this
--  library; they are extracted from the vendor's KingstVIS software
--  (see README.md) and looked up in, in order:
--    the directory given to Open, $KINGST_FIRMWARE_DIR, ./firmware,
--    firmware/ next to the program's bin/ (the source tree),
--    ~/.local/share/logicbridge/firmware,
--    share/logicbridge/firmware next to the program's bin/ (installed),
--    and where sigrok keeps them: ~/.local/share/sigrok-firmware,
--    /usr/local/share/sigrok-firmware, /usr/share/sigrok-firmware.

with Kingst.USB;

package Kingst.Device is

   type Analyzer is tagged limited private;

   --  Find the first analyzer, load firmware and bitstream as needed,
   --  and prepare it for use.  Log, if given, is told what happens.
   type Logger is access procedure (Message : String);

   procedure Open
     (A            : in out Analyzer;
      Firmware_Dir : String := "";
      Log          : Logger := null);

   procedure Close (A : in out Analyzer);

   function Is_Open (A : Analyzer) return Boolean;

   function Model (A : Analyzer) return Model_Info
     with Pre => A.Is_Open;

   --  "2020-04" from the EEPROM, or "" if it does not read back sane
   function Manufacture_Date (A : Analyzer) return String
     with Pre => A.Is_Open;

   --  The FPGA's run state register (see docs/PROTOCOL.md)
   function Run_State (A : Analyzer) return Unsigned_16
     with Pre => A.Is_Open;

   --  The inputs' current levels
   function Pin_State (A : Analyzer) return Channel_Mask
     with Pre => A.Is_Open;

   --  Input threshold, clamped to -4.0 .. 4.0 V
   procedure Set_Threshold (A : in out Analyzer; Volts : Float)
     with Pre => A.Is_Open;

   subtype PWM_Channel is Positive range 1 .. 2;

   --  Configure one PWM output, 1 Hz .. 20 MHz, 0 .. 100 % duty
   procedure Set_PWM
     (A            : in out Analyzer;
      Channel      : PWM_Channel;
      Enabled      : Boolean;
      Frequency_Hz : Float := 1_000.0;
      Duty_Percent : Float := 50.0)
     with Pre => A.Is_Open;

   --  The rate the analyzer actually samples at for a requested rate
   --  (the base clock divided by a whole number)
   function Effective_Rate
     (A : Analyzer; Rate_Hz : Unsigned_64) return Unsigned_64
     with Pre => A.Is_Open;

   --  Asked now and then during a capture whether to end it
   type Stop_Callback is access function return Boolean;

   --  Capture in streaming mode, Output'Length samples of the Channels
   --  at Rate_Hz, at most 100 MHz (Device_Error otherwise).  USB 2.0
   --  carries about 40 MB/s: 16 channels at 20 MHz, 4 at 50 MHz.  Blocks until done; Captured tells how many samples
   --  arrived (fewer if the data stopped coming).  Progress, if given,
   --  is called now and then with the count so far, and Stop asked
   --  whether to end early (with what has arrived).
   type Progress_Callback is access procedure (Captured : Natural);

   procedure Capture_Stream
     (A         : in out Analyzer;
      Rate_Hz   : Unsigned_64;
      Channels  : Channel_Mask;
      Threshold : Float;
      Output    : out Sample_Array;
      Captured  : out Natural;
      Progress  : Progress_Callback := null;
      Stop      : Stop_Callback := null)
     with Pre => A.Is_Open and then Channels /= 0;

   --  Streaming without end: each piece of samples, as it is decoded, goes
   --  to Consume, until Stop says to end (or about three hours at 100 MHz
   --  have passed).  Captured tells how many samples there were in all.
   --  Nothing is kept here, so a stream can be long, where Capture_Stream
   --  keeps every sample in Output.
   type Chunk_Callback is access procedure (Samples : Sample_Array);

   procedure Stream_Chunks
     (A         : in out Analyzer;
      Rate_Hz   : Unsigned_64;
      Channels  : Channel_Mask;
      Threshold : Float;
      Consume   : not null Chunk_Callback;
      Stop      : not null Stop_Callback;
      Captured  : out Long_Long_Integer)
     with Pre => A.Is_Open and then Channels /= 0;

   --  Hardware trigger, per channel.  All conditions must hold at once;
   --  at most one channel may have an edge.
   type Trigger_Condition is (Dont_Care, Low, High, Rising, Falling);
   type Trigger_Spec is array (Channel_Index) of Trigger_Condition;
   No_Trigger : constant Trigger_Spec := (others => Dont_Care);

   function Is_Valid (Trigger : Trigger_Spec) return Boolean;

   --  Triggers as text: "0r,3h" is D0 rising and D3 high (r rising,
   --  f falling, h high, l low); "" is no trigger.  Value raises
   --  Constraint_Error for text that is not a valid trigger.
   function Value (Text : String) return Trigger_Spec;
   function Image (Trigger : Trigger_Spec) return String;

   --  Where a condition is met in captured samples, as the host finds a
   --  stop condition (the hardware only starts on one): the first sample
   --  in From + 1 .. Last at which all its levels hold and its edge, if
   --  it has one, has just happened (the sample before was on the other
   --  side).  -1 if it is met nowhere there, or the condition is empty.
   --  A condition made ready for testing sample after sample: Matches
   --  tells whether it holds at Now, with Before the sample before it
   type Matcher is private;

   function To_Matcher (Condition : Trigger_Spec) return Matcher;
   function Is_Empty (M : Matcher) return Boolean;
   function Matches (M : Matcher; Before, Now : Sample) return Boolean
     with Inline;

   function Find
     (Condition : Trigger_Spec;
      Samples   : Sample_Array;
      From      : Natural;
      Last      : Natural) return Integer
     with Pre => From in Samples'Range and then Last <= Samples'Last;

   --  Capture into the analyzer's own memory, then read it back:
   --  Output'Length samples of the Channels at Rate_Hz.  With a trigger,
   --  Pre_Percent of the samples come before it, and Trigger_Sample
   --  tells where it is in Output (-1 if there is no trigger).  Waits at
   --  most Timeout for the trigger, on top of the time the samples take
   --  (Output'Length / Rate_Hz), before halting with what there is; Stop,
   --  if given, is asked now and then whether to give up.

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
     with Pre => A.Is_Open and then Channels /= 0
                 and then Is_Valid (Trigger) and then Pre_Percent <= 100
                 and then A.Model.Memory_Gbit > 0;

private

   type Matcher is record
      Level_Mask, Level_Value, Edge_Bit, Edge_Value : Channel_Mask := 0;
   end record;


   type PWM_Enables is array (PWM_Channel) of Boolean;

   type Analyzer is tagged limited record
      H          : USB.Handle := USB.Null_Handle;
      Open_Flag  : Boolean := False;
      Model_Idx  : Natural := 0;
      Date       : String (1 .. 7) := (others => ' ');
      PWM_On     : PWM_Enables := (others => False);
   end record;

end Kingst.Device;
