-- ***************************************************************************
--                      Kingst - Simulated Signals Body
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

package body Kingst.Simulator is

   use Kingst.Device;

   --  Bus traffic is kept as one frame of line states, one per tick:
   --  the frame repeats, the lines idle between frames
   package Tick_Vectors is new Ada.Containers.Vectors (Natural, Unsigned_8);

   ------------------------------------------------------------------
   --  I2C: ticks of a quarter bit (2.5 us), bit 0 = SCL, bit 1 = SDA
   ------------------------------------------------------------------

   I2C_Ticks_Per_Second : constant := 400_000;
   I2C_Frame_Ticks      : constant := 800;      --  2 ms
   I2C_Idle             : constant Unsigned_8 := 2#11#;

   function Build_I2C return Tick_Vectors.Vector is
      T : Tick_Vectors.Vector;

      procedure Add (SCL, SDA : Natural) is
      begin
         T.Append (Unsigned_8 (SCL + 2 * SDA));
      end Add;

      procedure Start is
      begin
         Add (1, 1); Add (1, 0); Add (0, 0);
      end Start;

      procedure Stop is
      begin
         Add (0, 0); Add (1, 0); Add (1, 1);
      end Stop;

      procedure Bit (B : Natural) is
      begin
         Add (0, B); Add (1, B); Add (1, B); Add (0, B);
      end Bit;

      procedure Byte (V : Unsigned_8; Ack : Boolean) is
      begin
         for I in reverse 0 .. 7 loop
            Bit (Natural (Shift_Right (V, I) and 1));
         end loop;
         Bit (if Ack then 0 else 1);
      end Byte;
   begin
      Start;
      Byte (I2C_Write_Address * 2, True);
      Byte (16#00#, True);
      Byte (16#AF#, True);
      Stop;
      for I in 1 .. 8 loop
         Add (1, 1);
      end loop;
      Start;
      Byte (I2C_Read_Address * 2 + 1, True);
      Byte (16#12#, True);
      Byte (16#34#, False);
      Stop;
      return T;
   end Build_I2C;

   ------------------------------------------------------------------
   --  SPI: ticks of a fifth of a clock (0.2 us); the clock is high for
   --  one of the five, as clocks made in software often are uneven,
   --  which a decoder must not mind.  Bit 0 = SCK, 1 = MOSI,
   --  2 = MISO, 3 = CS
   ------------------------------------------------------------------

   SPI_Ticks_Per_Second : constant := 5_000_000;
   SPI_Frame_Ticks      : constant := 5_000;    --  1 ms
   SPI_Idle             : constant Unsigned_8 := 2#1100#;   --  CS, MISO high

   function Build_SPI return Tick_Vectors.Vector is
      T : Tick_Vectors.Vector;

      procedure Add (SCK, MOSI, MISO, CS : Natural) is
      begin
         T.Append (Unsigned_8 (SCK + 2 * MOSI + 4 * MISO + 8 * CS));
      end Add;

      function Bit (V : Unsigned_8; I : Natural) return Natural is
        (Natural (Shift_Right (V, I) and 1));
   begin
      Add (0, 0, 1, 0);   --  CS goes low before the first clock
      for K in SPI_MOSI'Range loop
         for I in reverse 0 .. 7 loop
            for Low in 1 .. 4 loop
               Add (0, Bit (SPI_MOSI (K), I), Bit (SPI_MISO (K), I), 0);
               pragma Unreferenced (Low);
            end loop;
            Add (1, Bit (SPI_MOSI (K), I), Bit (SPI_MISO (K), I), 0);
         end loop;
      end loop;
      Add (0, 0, 1, 0);
      return T;
   end Build_SPI;

   ------------------------------------------------------------------
   --  1-Wire: ticks of 1 us, the line's level
   ------------------------------------------------------------------

   One_Wire_Frame_Ticks : constant := 10_000;    --  10 ms

   function Build_One_Wire return Tick_Vectors.Vector is
      T : Tick_Vectors.Vector;

      procedure Level (High : Natural; Us : Natural) is
      begin
         for I in 1 .. Us loop
            T.Append (Unsigned_8 (High));
         end loop;
      end Level;

      --  A time slot of 70 us: a 1 is a low of 6 us, a 0 one of 60 us
      procedure Byte (V : Unsigned_8) is
      begin
         for I in 0 .. 7 loop
            if (Shift_Right (V, I) and 1) = 1 then
               Level (0, 6);
               Level (1, 64);
            else
               Level (0, 60);
               Level (1, 10);
            end if;
         end loop;
      end Byte;
   begin
      Level (1, 100);
      Level (0, 480);           --  reset
      Level (1, 70);
      Level (0, 120);           --  presence
      Level (1, 330);
      Byte (One_Wire_Command);
      Level (1, 100);
      for B of One_Wire_ROM loop
         Byte (B);
      end loop;
      return T;
   end Build_One_Wire;

   ------------------------------------------------------------------
   --  CAN: ticks of a bit (4 us), the line's level, high recessive
   ------------------------------------------------------------------

   CAN_Frame_Ticks : constant := 500;            --  2 ms

   function Build_CAN return Tick_Vectors.Vector is
      T : Tick_Vectors.Vector;

      --  One frame: its bits before stuffing, then stuffed, with the CRC
      procedure Frame (Id : Unsigned_32; Extended : Boolean; Data : Byte_Array) is
         package Bit_Vectors is new Ada.Containers.Vectors (Natural, Boolean);
         Bits : Bit_Vectors.Vector;
         CRC  : Unsigned_16 := 0;

         procedure Put (V : Unsigned_32; N : Natural) is
         begin
            for I in reverse 0 .. N - 1 loop
               Bits.Append ((Shift_Right (V, I) and 1) = 1);
            end loop;
         end Put;
      begin
         Put (0, 1);                                    --  start of frame
         if Extended then
            Put (Shift_Right (Id, 18), 11);
            Put (1, 1);                                 --  SRR
            Put (1, 1);                                 --  IDE
            Put (Id and 16#3FFFF#, 18);
            Put (0, 1);                                 --  RTR
            Put (0, 2);                                 --  r1, r0
         else
            Put (Id, 11);
            Put (0, 1);                                 --  RTR
            Put (0, 1);                                 --  IDE
            Put (0, 1);                                 --  r0
         end if;
         Put (Unsigned_32 (Data'Length), 4);
         for B of Data loop
            Put (Unsigned_32 (B), 8);
         end loop;
         for B of Bits loop
            declare
               Top : constant Boolean := (CRC and 16#4000#) /= 0;
            begin
               CRC := Shift_Left (CRC, 1) and 16#7FFF#;
               if Top /= B then
                  CRC := CRC xor 16#4599#;
               end if;
            end;
         end loop;
         Put (Unsigned_32 (CRC), 15);
         --  Stuffed: after five equal bits, one of the other level
         declare
            Run  : Natural := 0;
            Last : Boolean := True;
         begin
            for B of Bits loop
               T.Append (if B then 1 else 0);
               if B = Last then
                  Run := Run + 1;
               else
                  Last := B;
                  Run := 1;
               end if;
               if Run = 5 then
                  Last := not B;
                  T.Append (if Last then 1 else 0);
                  Run := 1;
               end if;
            end loop;
         end;
         T.Append (1);                                  --  CRC delimiter
         T.Append (0);                                  --  acknowledged
         for I in 1 .. 8 loop                           --  delimiter, EOF
            T.Append (1);
         end loop;
      end Frame;
   begin
      for I in 1 .. 20 loop
         T.Append (1);
      end loop;
      Frame (CAN_Id, False, CAN_Data);
      for I in 1 .. 20 loop
         T.Append (1);
      end loop;
      Frame (CAN_Ext_Id, True, CAN_Ext_Data);
      return T;
   end Build_CAN;

   ------------------------------------------------------------------
   --  WS2812: ticks of 50 ns, 25 to a bit: a 0 is high for 0.4 us, a 1
   --  for 0.8 us
   ------------------------------------------------------------------

   WS2812_Ticks_Per_Second : constant := 20_000_000;
   WS2812_Frame_Ticks      : constant := 20_000;     --  1 ms

   function Build_WS2812 return Tick_Vectors.Vector is
      T : Tick_Vectors.Vector;
   begin
      for C of WS2812_Colours loop
         declare
            R : constant Unsigned_32 := Shift_Right (C, 16) and 16#FF#;
            G : constant Unsigned_32 := Shift_Right (C, 8) and 16#FF#;
            B : constant Unsigned_32 := C and 16#FF#;
            Wire : constant Unsigned_32 :=
              Shift_Left (G, 16) or Shift_Left (R, 8) or B;
         begin
            for I in reverse 0 .. 23 loop
               declare
                  High : constant Natural :=
                    (if (Shift_Right (Wire, I) and 1) = 1 then 16 else 8);
               begin
                  for K in 1 .. 25 loop
                     T.Append (if K <= High then 1 else 0);
                  end loop;
               end;
            end loop;
         end;
      end loop;
      return T;
   end Build_WS2812;

   I2C_Frame : constant Tick_Vectors.Vector := Build_I2C;
   SPI_Frame : constant Tick_Vectors.Vector := Build_SPI;
   One_Wire_Frame : constant Tick_Vectors.Vector := Build_One_Wire;
   CAN_Frame : constant Tick_Vectors.Vector := Build_CAN;
   WS2812_Frame : constant Tick_Vectors.Vector := Build_WS2812;

   UART_Frame_Bits : constant := UART_Text'Length * 10 + 100;

   function UART_Level (Bit_Index : Unsigned_64) return Boolean is
      B : constant Natural := Natural (Bit_Index mod UART_Frame_Bits);
   begin
      if B >= UART_Text'Length * 10 then
         return True;
      end if;
      declare
         C : constant Unsigned_8 :=
           Unsigned_8 (Character'Pos (UART_Text (UART_Text'First + B / 10)));
         K : constant Natural := B mod 10;
      begin
         return (case K is
                    when 0      => False,
                    when 9      => True,
                    when others => (Shift_Right (C, K - 1) and 1) = 1);
      end;
   end UART_Level;

   function Frame_Tick
     (Frame : Tick_Vectors.Vector; Frame_Ticks : Natural;
      Idle  : Unsigned_8; Tick : Unsigned_64) return Unsigned_8
   is
      K : constant Natural := Natural (Tick mod Unsigned_64 (Frame_Ticks));
   begin
      return (if K < Natural (Frame.Length) then Frame (K) else Idle);
   end Frame_Tick;

   ------------------------------------------------------------------
   --  I2S: ticks of half a bit clock; 32 bits a frame, left then right.
   --  Word select and data change as the clock falls, at the start of a
   --  bit, and word select leads the data by one bit (Philips).
   ------------------------------------------------------------------

   I2S_Ticks_Per_Second : constant := 2 * 32 * I2S_Frame_Rate;

   --  Bit clock, word select and data, as bits 0, 1, 2
   function I2S_Lines (Tick : Unsigned_64) return Sample is
      Bit   : constant Unsigned_64 := Tick / 2;
      Slot  : constant Natural := Natural (Bit mod 32);
      Frame : constant Unsigned_64 := Bit / 32;
      Word  : constant Unsigned_64 :=
        ((if Slot < 16 then I2S_Left else I2S_Right) + Frame) mod 16#1_0000#;
      Clock : constant Sample := Sample (Tick mod 2);
      WS    : constant Sample := (if (Slot + 1) mod 32 >= 16 then 2 else 0);
      Data  : constant Sample :=
        Sample (Shift_Right (Word, 15 - Slot mod 16) and 1) * 4;
   begin
      return Clock or WS or Data;
   end I2S_Lines;

   procedure Generate
     (Rate_Hz  : Unsigned_64;
      Channels : Channel_Mask;
      Start    : Unsigned_64;
      Output   : out Sample_Array)
   is
      Rate : constant Unsigned_64 := Unsigned_64'Max (1, Rate_Hz);
   begin
      for I in Output'Range loop
         declare
            N : constant Unsigned_64 :=
              Start + Unsigned_64 (I - Output'First);
            S : Sample := 0;
            I2C : constant Unsigned_8 :=
              Frame_Tick (I2C_Frame, I2C_Frame_Ticks, I2C_Idle,
                          N * I2C_Ticks_Per_Second / Rate);
            SPI : constant Unsigned_8 :=
              Frame_Tick (SPI_Frame, SPI_Frame_Ticks, SPI_Idle,
                          N * SPI_Ticks_Per_Second / Rate);
         begin
            if (N * 2_000 / Rate) mod 2 = 0 then
               S := S or 2#1#;
            end if;
            if UART_Level (N * UART_Baud / Rate) then
               S := S or 2#10#;
            end if;
            S := S or Shift_Left (Sample (I2C), 2);
            S := S or Shift_Left (Sample (SPI), 4);
            if (N * 40_000 / Rate) mod 4 = 0 then
               S := S or 2#1_0000_0000#;
            end if;
            S := S or Shift_Left
              (I2S_Lines (N * I2S_Ticks_Per_Second / Rate), 9);
            S := S or Shift_Left (Sample (Frame_Tick
              (One_Wire_Frame, One_Wire_Frame_Ticks, 1,
               N * 1_000_000 / Rate)), 12);
            S := S or Shift_Left (Sample (Frame_Tick
              (CAN_Frame, CAN_Frame_Ticks, 1, N * CAN_Bitrate / Rate)), 13);
            S := S or Shift_Left (Sample (Frame_Tick
              (WS2812_Frame, WS2812_Frame_Ticks, 0,
               N * WS2812_Ticks_Per_Second / Rate)), 14);
            Output (I) := S and Channels;
         end;
      end loop;
   end Generate;

   function Matches
     (Trigger           : Trigger_Spec;
      Previous, Current : Sample) return Boolean
   is
   begin
      for Ch in Channel_Index loop
         declare
            Bit : constant Sample := Shift_Left (1, Ch);
            Was : constant Boolean := (Previous and Bit) /= 0;
            Is_High : constant Boolean := (Current and Bit) /= 0;
         begin
            case Trigger (Ch) is
               when Dont_Care => null;
               when Low     => if Is_High then return False; end if;
               when High    => if not Is_High then return False; end if;
               when Rising  => if Was or else not Is_High then
                                  return False;
                               end if;
               when Falling => if not Was or else Is_High then
                                  return False;
                               end if;
            end case;
         end;
      end loop;
      return True;
   end Matches;

   procedure Capture
     (Rate_Hz        : Unsigned_64;
      Channels       : Channel_Mask;
      Trigger        : Trigger_Spec;
      Pre_Percent    : Natural;
      Output         : out Sample_Array;
      Trigger_Sample : out Integer)
   is
      Pre    : constant Unsigned_64 :=
        Unsigned_64 (Output'Length) * Unsigned_64 (Pre_Percent) / 100;
      Chunk  : Sample_Array (0 .. 65_535);
      --  Give up after the equivalent of four seconds of signal
      Limit  : constant Unsigned_64 := 4 * Unsigned_64'Max (1, Rate_Hz);
      From   : Unsigned_64 := Unsigned_64'Max (1, Pre) - 1;
      Found  : Integer := -1;
   begin
      Trigger_Sample := -1;
      if Trigger = No_Trigger then
         Generate (Rate_Hz, Channels, 0, Output);
         return;
      end if;

      --  The first point at or after Pre that meets the trigger; the
      --  trigger may involve channels that are not captured
      Search :
      while From < Pre + Limit loop
         Generate (Rate_Hz, Channel_Mask'Last, From, Chunk);
         for I in Chunk'First + 1 .. Chunk'Last loop
            if From + Unsigned_64 (I) >= Pre
              and then Matches (Trigger, Chunk (I - 1), Chunk (I))
            then
               Found := Integer (From + Unsigned_64 (I));
               exit Search;
            end if;
         end loop;
         From := From + Unsigned_64 (Chunk'Length - 1);
      end loop Search;

      if Found < 0 then
         Generate (Rate_Hz, Channels, 0, Output);
      else
         Generate (Rate_Hz, Channels, Unsigned_64 (Found) - Pre, Output);
         Trigger_Sample := Integer (Pre);
      end if;
   end Capture;

end Kingst.Simulator;
