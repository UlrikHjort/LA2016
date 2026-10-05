-- ***************************************************************************
--                      Kingst - Run-Length Sample Decoder Specification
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

--  Turns data read back from the analyzer's sample memory into samples.
--
--  The memory holds 16-byte transfers.  Each has five packets of a
--  16-bit sample (all channels, little endian) and an 8-bit repeat
--  count, then one sequence byte:
--
--     sample0 lo, hi, count0, ..., sample4 lo, hi, count4, sequence
--
--  A packet stands for its sample repeated count times, so slowly
--  changing signals take little memory.  The analyzer reports the
--  trigger position as a number of packets; the decoder turns that into
--  a sample index.
--
--  The decoder keeps state between calls, so the data can be fed in
--  pieces of any size.

package Kingst.RLE is

   Transfer_Size       : constant := 16;
   Packets_Per_Transfer : constant := 5;

   type Decoder is private;

   --  Prepare for a new download.  Trigger_Packet is the count of
   --  packets before the trigger, or -1 if there is no trigger.
   procedure Start (D : out Decoder; Trigger_Packet : Integer := -1);

   --  Decode Data, appending samples to Output after Filled and
   --  advancing Filled.  Samples that do not fit in Output are dropped.
   procedure Feed
     (D      : in out Decoder;
      Data   : Byte_Array;
      Output : in out Sample_Array;
      Filled : in out Natural);

   --  Sample index of the trigger, -1 if none was seen (yet)
   function Trigger_Sample (D : Decoder) return Integer;

private

   type Decoder is record
      Pending        : Byte_Array (0 .. Transfer_Size - 1) := (others => 0);
      Pending_Count  : Natural := 0;      --  bytes of a split transfer
      Packets        : Natural := 0;      --  packets decoded so far
      Samples        : Natural := 0;      --  samples decoded so far
      Trigger_Packet : Integer := -1;
      Trigger_At     : Integer := -1;
   end record;

end Kingst.RLE;
