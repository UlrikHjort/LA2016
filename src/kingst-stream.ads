-- ***************************************************************************
--                      Kingst - Streaming Sample Decoder Specification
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

--  Turns the analyzer's streaming-mode data into samples.
--
--  In streaming mode the data is not compressed and not organised by
--  time.  It is a sequence of little-endian 16-bit words, one per
--  enabled channel in turn (lowest channel first); each word holds 16
--  consecutive samples of that one channel, the earliest in bit 0.  When
--  every enabled channel has had its word, 16 samples are complete and
--  the next round starts with the first channel again.  Disabled
--  channels take no space and read as 0.
--
--  The decoder keeps state between calls, so the data can be fed in
--  pieces of any size, as USB delivers it.

package Kingst.Stream is

   type Decoder is private;

   --  Prepare for a new capture of these channels, skipping the first
   --  Skip_Rounds rounds of data (16 samples each)
   procedure Start
     (D : out Decoder; Enabled : Channel_Mask; Skip_Rounds : Natural := 0);

   --  Decode Data, appending samples to Output after Filled and
   --  advancing Filled.  Samples that do not fit in Output are dropped.
   procedure Feed
     (D      : in out Decoder;
      Data   : Byte_Array;
      Output : in out Sample_Array;
      Filled : in out Natural);

   --  Bytes of stream data that carry Samples samples (rounded up to a
   --  whole round of 16) of Enabled channels
   function Bytes_For
     (Samples : Natural; Enabled : Channel_Mask) return Natural;

private

   type Mask_Array is array (Channel_Index) of Channel_Mask;

   type Decoder is record
      Masks     : Mask_Array := (others => 0);  --  enabled, in order
      Count     : Natural := 0;                 --  enabled channels
      Channel   : Natural := 0;                 --  next word's channel
      Round     : Sample_Array (0 .. 15) := (others => 0);
      Low_Byte  : Unsigned_8 := 0;
      Have_Low  : Boolean := False;             --  a word split by Feed
      Skip      : Natural := 0;                 --  rounds still to skip
   end record;

end Kingst.Stream;
