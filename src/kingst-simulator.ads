-- ***************************************************************************
--                      Kingst - Simulated Signals Specification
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

--  Test signals, as an analyzer would capture them, for developing and
--  testing without hardware (logicbridge-server --sim) and for the
--  decoder tests.  Time 0 is the start of every pattern.
--
--    D0      1 kHz square wave, 50 %
--    D1      UART 115200 8N1: "Hello from LogicBridge!" CR LF, then idle
--            for 100 bit times, repeated
--    D2, D3  I2C at 100 kHz, SCL and SDA, every 2 ms: a write of 00 AF
--            to 3C, then a read of 12 34 from 48 (the last byte NACKed)
--    D4..D7  SPI at 1 MHz, mode 0, MSB first: SCK, MOSI, MISO, CS (active
--            low), every 1 ms: MOSI 9F 00 00 00, MISO FF EF 40 18.  The
--            clock is high only a fifth of the time, as clocks made in
--            software often are uneven.
--    D8      10 kHz, 25 % high
--    D9..11  I2S (Philips) at 48 kHz, 16-bit stereo: bit clock
--            (1.536 MHz), word select, data.  Frame N carries left
--            1000h + N and right 8000h + N (mod 10000h)
--    D12     1-Wire, every 10 ms: a reset and a device's presence, the
--            command Read ROM (33), and the device's ROM code
--            28 0A 1B 2C 3D 4E 5F AC (family 28, serial, CRC)
--    D13     CAN at 250 kbit/s, every 2 ms: a standard frame, identifier
--            123h, data CA FE, then an extended one, identifier
--            1ABCDEFh, data 01 02 03; both acknowledged
--    D14     WS2812 at 800 kHz, every 1 ms: four LEDs, red, green, blue
--            and 123456h (as RGB; sent G, R, B)
--    D15     low

with Kingst.Device;

package Kingst.Simulator is

   --  Output (I) is the inputs at time (Start + I) / Rate_Hz seconds;
   --  channels outside Channels read as low
   procedure Generate
     (Rate_Hz  : Unsigned_64;
      Channels : Channel_Mask;
      Start    : Unsigned_64;
      Output   : out Sample_Array);

   --  Whether the step from Previous to Current meets Trigger
   function Matches
     (Trigger           : Kingst.Device.Trigger_Spec;
      Previous, Current : Sample) return Boolean;

   --  A capture as Capture_Buffer would make it: Output'Length samples,
   --  Pre_Percent of them before the first point that meets Trigger
   --  (Trigger_Sample, -1 if there is no trigger or it is not met)
   procedure Capture
     (Rate_Hz        : Unsigned_64;
      Channels       : Channel_Mask;
      Trigger        : Kingst.Device.Trigger_Spec;
      Pre_Percent    : Natural;
      Output         : out Sample_Array;
      Trigger_Sample : out Integer);

   --  The UART text and the I2C and SPI bytes, for tests
   UART_Baud    : constant := 115_200;
   UART_Text    : constant String :=
     "Hello from LogicBridge!" & ASCII.CR & ASCII.LF;
   I2C_Write_Address : constant := 16#3C#;
   I2C_Read_Address  : constant := 16#48#;
   SPI_MOSI     : constant Byte_Array := (16#9F#, 16#00#, 16#00#, 16#00#);
   SPI_MISO     : constant Byte_Array := (16#FF#, 16#EF#, 16#40#, 16#18#);
   One_Wire_Command : constant := 16#33#;
   One_Wire_ROM : constant Byte_Array :=
     (16#28#, 16#0A#, 16#1B#, 16#2C#, 16#3D#, 16#4E#, 16#5F#, 16#AC#);
   CAN_Bitrate  : constant := 250_000;
   CAN_Id       : constant := 16#123#;
   CAN_Data     : constant Byte_Array := (16#CA#, 16#FE#);
   CAN_Ext_Id   : constant := 16#1ABCDEF#;
   CAN_Ext_Data : constant Byte_Array := (16#01#, 16#02#, 16#03#);
   type Colour_List is array (Natural range <>) of Unsigned_32;
   WS2812_Colours : constant Colour_List :=
     (16#FF0000#, 16#00FF00#, 16#0000FF#, 16#123456#);
   I2S_Frame_Rate : constant := 48_000;
   I2S_Left     : constant := 16#1000#;   --  plus the frame number
   I2S_Right    : constant := 16#8000#;

end Kingst.Simulator;
