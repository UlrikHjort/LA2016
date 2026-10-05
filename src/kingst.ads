-- ***************************************************************************
--                      Kingst - Logic Analyzer Root Specification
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

--  Root of the Kingst logic analyzer library: common types, exceptions
--  and the table of known models.  The LA1010 (and its InnoMaker
--  rebadge) belongs to a family of Kingst analyzers that share one USB
--  protocol; see docs/PROTOCOL.md.

with Ada.Unchecked_Deallocation;
with Interfaces;  use Interfaces;

package Kingst is

   --  No analyzer found, it cannot be opened, or it answered unexpectedly
   Device_Error   : exception;

   --  An MCU firmware or FPGA bitstream file is missing or unreadable
   Firmware_Error : exception;

   type Byte_Array is array (Natural range <>) of aliased Unsigned_8;
   type Byte_Array_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation
     (Byte_Array, Byte_Array_Access);

   Max_Channels : constant := 16;
   subtype Channel_Index is Natural range 0 .. Max_Channels - 1;

   --  Bit N stands for channel N
   subtype Channel_Mask is Unsigned_16;

   --  One sample: the state of all 16 inputs, bit N being channel N
   subtype Sample is Unsigned_16;
   type Sample_Array is array (Natural range <>) of Sample;
   type Sample_Array_Access is access Sample_Array;
   procedure Free is new Ada.Unchecked_Deallocation
     (Sample_Array, Sample_Array_Access);

   function Channel_Count (Mask : Channel_Mask) return Natural;

   --  Models are told apart by a magic byte (and sometimes a second
   --  one) in the analyzer's EEPROM; the model decides which FPGA
   --  bitstream to load.
   type Model_Info is record
      Magic, Magic2 : Unsigned_8;
      Name          : String (1 .. 6);
      FPGA_Stem     : String (1 .. 8);   --  padded with spaces
      Max_Rate      : Unsigned_64;       --  Hz
      Channels      : Positive;
      Memory_Gbit   : Natural;           --  0: no memory, streams only
      Base_Clock    : Unsigned_64;       --  Hz; rate = base / divider
   end record;

   type Model_Table is array (Positive range <>) of Model_Info;

   Models : constant Model_Table :=
     ((16#02#, 16#01#, "LA2016", "la2016a1", 200_000_000, 16, 1, 200_000_000),
      (16#02#, 16#00#, "LA2016", "la2016  ", 200_000_000, 16, 1, 200_000_000),
      (16#03#, 16#01#, "LA1016", "la1016a1", 100_000_000, 16, 1, 100_000_000),
      (16#03#, 16#00#, "LA1016", "la1016  ", 100_000_000, 16, 1, 100_000_000),
      (16#04#, 16#00#, "LA1010", "la1010a0", 100_000_000, 16, 0, 800_000_000),
      (16#07#, 16#00#, "LA1010", "la1010a1", 100_000_000, 16, 0, 800_000_000),
      (16#08#, 16#00#, "LA2016", "la2016a1", 200_000_000, 16, 1, 200_000_000),
      (16#09#, 16#00#, "LA1016", "la1016a1", 100_000_000, 16, 1, 100_000_000),
      (16#0A#, 16#00#, "LA1010", "la1010a2", 100_000_000, 16, 0, 800_000_000),
      (16#0B#, 16#10#, "LA2016", "la2016a2", 200_000_000, 16, 1, 200_000_000));

   --  Index into Models of the model with these magic bytes, 0 if none.
   --  A table entry with Magic2 = 0 matches any second byte.
   function Find_Model (Magic, Magic2 : Unsigned_8) return Natural;

end Kingst;
