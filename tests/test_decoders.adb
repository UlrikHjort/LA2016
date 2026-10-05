-- ***************************************************************************
--                      Kingst - Decoder Tests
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

--  Tests of the sample decoders on hand-made data; no analyzer needed.
--  Run by `make check`.

with Ada.Command_Line;
with Ada.Text_IO;   use Ada.Text_IO;
with Interfaces;    use Interfaces;
with Kingst;        use Kingst;
with Kingst.Device;
with Kingst.RLE;
with Kingst.Stream;

procedure Test_Decoders is

   Failures : Natural := 0;
   Checks   : Natural := 0;

   procedure Check (Condition : Boolean; What : String) is
   begin
      Checks := Checks + 1;
      if not Condition then
         Failures := Failures + 1;
         Put_Line ("FAIL: " & What);
      end if;
   end Check;

   ------------------------------------------------------------------
   --  Streaming layout
   ------------------------------------------------------------------

   --  Channels 0 and 2 enabled; D0 alternates 1,0,1,0... (word 16#5555#)
   --  and D2 is high for the first 8 samples (word 16#00FF#)
   procedure Stream_Two_Channels is
      Data : constant Byte_Array :=
        (16#55#, 16#55#, 16#FF#, 16#00#);
      D      : Kingst.Stream.Decoder;
      Output : Sample_Array (0 .. 15);
      Filled : Natural := 0;
   begin
      Kingst.Stream.Start (D, 2#101#);
      Kingst.Stream.Feed (D, Data, Output, Filled);
      Check (Filled = 16, "stream: 16 samples from one round");
      for I in 0 .. 15 loop
         declare
            Want : Sample := 0;
         begin
            if I mod 2 = 0 then
               Want := Want or 1;
            end if;
            if I < 8 then
               Want := Want or 4;
            end if;
            Check (Output (I) = Want,
                   "stream: sample" & I'Image & " =" & Output (I)'Image
                   & ", want" & Want'Image);
         end;
      end loop;
   end Stream_Two_Channels;

   --  The same data fed one byte at a time decodes the same
   procedure Stream_Split_Feed is
      Data : constant Byte_Array :=
        (16#55#, 16#55#, 16#FF#, 16#00#, 16#0F#, 16#F0#, 16#00#, 16#FF#);
      D1, D2   : Kingst.Stream.Decoder;
      Out1, Out2 : Sample_Array (0 .. 31) := (others => 0);
      F1, F2   : Natural := 0;
   begin
      Kingst.Stream.Start (D1, 2#101#);
      Kingst.Stream.Feed (D1, Data, Out1, F1);
      Kingst.Stream.Start (D2, 2#101#);
      for I in Data'Range loop
         Kingst.Stream.Feed (D2, Data (I .. I), Out2, F2);
      end loop;
      Check (F1 = 32 and then F2 = 32, "stream split: 32 samples");
      Check (Out1 = Out2, "stream split: same samples");
   end Stream_Split_Feed;

   --  Output full: the rest is dropped, Filled stops at the end
   procedure Stream_Overflow is
      Data   : constant Byte_Array (0 .. 7) := (others => 16#FF#);
      D      : Kingst.Stream.Decoder;
      Output : Sample_Array (0 .. 9);
      Filled : Natural := 0;
   begin
      Kingst.Stream.Start (D, 1);
      Kingst.Stream.Feed (D, Data, Output, Filled);
      Check (Filled = 10, "stream overflow: stops at Output'Length");
   end Stream_Overflow;

   --  Skipped rounds give no samples
   procedure Stream_Skip is
      Data   : constant Byte_Array :=
        (16#FF#, 16#FF#, 16#FF#, 16#FF#, 16#01#, 16#00#, 16#00#, 16#00#);
      D      : Kingst.Stream.Decoder;
      Output : Sample_Array (0 .. 31) := (others => 16#EEEE#);
      Filled : Natural := 0;
   begin
      Kingst.Stream.Start (D, 2#11#, Skip_Rounds => 1);
      Kingst.Stream.Feed (D, Data, Output, Filled);
      Check (Filled = 16, "stream skip: one round left");
      Check (Output (0) = 1 and then Output (1) = 0,
             "stream skip: the second round's samples");
   end Stream_Skip;

   procedure Stream_Sizes is
   begin
      Check (Kingst.Stream.Bytes_For (16, 1) = 2, "bytes for 16 x 1");
      Check (Kingst.Stream.Bytes_For (17, 1) = 4, "bytes for 17 x 1");
      Check (Kingst.Stream.Bytes_For (32, 16#FF#) = 32, "bytes for 32 x 8");
   end Stream_Sizes;

   ------------------------------------------------------------------
   --  Run-length layout (sample memory)
   ------------------------------------------------------------------

   --  One transfer: 5 packets of (sample, count), then a sequence byte
   function Transfer (S1 : Sample; C1 : Unsigned_8;
                      S2 : Sample; C2 : Unsigned_8;
                      S3 : Sample; C3 : Unsigned_8;
                      S4 : Sample; C4 : Unsigned_8;
                      S5 : Sample; C5 : Unsigned_8) return Byte_Array
   is
      function P (S : Sample; C : Unsigned_8) return Byte_Array is
        ((Unsigned_8 (S and 16#FF#), Unsigned_8 (Shift_Right (S, 8)), C));
   begin
      return P (S1, C1) & P (S2, C2) & P (S3, C3) & P (S4, C4) & P (S5, C5)
             & Byte_Array'(0 => 16#A5#);
   end Transfer;

   procedure RLE_Basic is
      Data : constant Byte_Array :=
        Transfer (16#0001#, 3, 16#8000#, 2, 16#0000#, 0,
                  16#1234#, 1, 16#FFFF#, 4);
      D      : Kingst.RLE.Decoder;
      Output : Sample_Array (0 .. 99) := (others => 16#EEEE#);
      Filled : Natural := 0;
      Want   : constant Sample_Array :=
        (1, 1, 1, 16#8000#, 16#8000#, 16#1234#,
         16#FFFF#, 16#FFFF#, 16#FFFF#, 16#FFFF#);
   begin
      Check (Data'Length = Kingst.RLE.Transfer_Size, "RLE transfer size");
      Kingst.RLE.Start (D);
      Kingst.RLE.Feed (D, Data, Output, Filled);
      Check (Filled = 10, "RLE: 10 samples, got" & Filled'Image);
      Check (Output (0 .. 9) = Want, "RLE: samples");
      Check (Output (10) = 16#EEEE#, "RLE: nothing written past the end");
      Check (Kingst.RLE.Trigger_Sample (D) = -1, "RLE: no trigger");
   end RLE_Basic;

   --  The trigger comes after 6 packets: 5 of the first transfer (count
   --  1 each) and 1 of the second (count 10), so at sample 15
   procedure RLE_Trigger_And_Split is
      Data : constant Byte_Array :=
        Transfer (1, 1, 2, 1, 3, 1, 4, 1, 5, 1)
        & Transfer (6, 10, 7, 1, 8, 1, 9, 1, 10, 1);
      D      : Kingst.RLE.Decoder;
      Output : Sample_Array (0 .. 99);
      Filled : Natural := 0;
   begin
      Kingst.RLE.Start (D, Trigger_Packet => 6);
      --  Feed in odd-sized pieces that split transfers
      Kingst.RLE.Feed (D, Data (0 .. 6), Output, Filled);
      Kingst.RLE.Feed (D, Data (7 .. 20), Output, Filled);
      Kingst.RLE.Feed (D, Data (21 .. Data'Last), Output, Filled);
      Check (Filled = 19, "RLE split: 19 samples, got" & Filled'Image);
      Check (Output (4) = 5 and then Output (5) = 6 and then Output (14) = 6
             and then Output (15) = 7 and then Output (18) = 10,
             "RLE split: samples");
      Check (Kingst.RLE.Trigger_Sample (D) = 15,
             "RLE: trigger at 15, got"
             & Kingst.RLE.Trigger_Sample (D)'Image);
   end RLE_Trigger_And_Split;

   procedure RLE_Trigger_At_Start is
      D : Kingst.RLE.Decoder;
   begin
      Kingst.RLE.Start (D, Trigger_Packet => 0);
      Check (Kingst.RLE.Trigger_Sample (D) = 0, "RLE: trigger at start");
   end RLE_Trigger_At_Start;

   ------------------------------------------------------------------
   --  Models
   ------------------------------------------------------------------

   procedure Model_Lookup is
   begin
      --  The unit this was developed on: only the backup copy of the
      --  magic carries the second byte
      Check (Find_Model (16#0B#, 16#10#) /= 0
             and then Models (Find_Model (16#0B#, 16#10#)).Name = "LA2016",
             "model 0b/10 is an LA2016");
      Check (Models (Find_Model (16#0A#, 0)).Memory_Gbit = 0,
             "model 0a (LA1010) has no memory");
      Check (Find_Model (16#02#, 16#01#) /= Find_Model (16#02#, 16#00#),
             "model 02: second byte tells revisions apart");
      Check (Find_Model (16#FE#, 0) = 0, "unknown model");
      Check (Channel_Count (16#8001#) = 2, "channel count");
   end Model_Lookup;

   --  Finding a stop condition in samples
   procedure Find_Condition is
      use Kingst.Device;
      --  D0 high from 3 to 6, D1 high from 5 on
      S : constant Sample_Array :=
        (0, 0, 0, 1, 1, 3, 2, 2, 3, 3);
   begin
      Check (Find (Value ("0f"), S, 0, S'Last) = 6, "find: D0 falling");
      Check (Find (Value ("0r"), S, 0, S'Last) = 3, "find: D0 rising");
      Check (Find (Value ("0r"), S, 3, S'Last) = 8, "find: D0 rising again");
      Check (Find (Value ("0h,1h"), S, 0, S'Last) = 5, "find: two levels");
      Check (Find (Value ("0f,1h"), S, 0, S'Last) = 6, "find: edge and level");
      Check (Find (Value ("0f,1l"), S, 0, S'Last) = -1, "find: never met");
      Check (Find (Value ("0l"), S, 4, S'Last) = 6, "find: a level, from 4");
      Check (Find (No_Trigger, S, 0, S'Last) = -1, "find: no condition");
      Check (Find (Value ("0r"), S, 0, 2) = -1, "find: only up to Last");
   end Find_Condition;

begin
   Stream_Two_Channels;
   Find_Condition;
   Stream_Split_Feed;
   Stream_Overflow;
   Stream_Sizes;
   Stream_Skip;
   RLE_Basic;
   RLE_Trigger_And_Split;
   RLE_Trigger_At_Start;
   Model_Lookup;

   if Failures = 0 then
      Put_Line ("test_decoders: all" & Checks'Image & " checks passed");
   else
      Put_Line ("test_decoders:" & Failures'Image & " of" & Checks'Image
                & " checks failed");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_Decoders;
