-- ***************************************************************************
--                      LogicBridge Server - Capture Store Specification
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

--  The server's capture: the samples, and what the protocol's views and
--  measurements need from them.
--
--  A capture of 100 million samples is far too much to send to a GUI
--  that shows a few thousand pixel columns, so the server sends views:
--  for each column, which channels are high somewhere in it and which
--  are high all through it.  A channel that is neither is low all
--  through, one that is high somewhere but not everywhere changes in
--  the column.  To make any view quick, the capture is summarised once
--  in a pyramid of blocks of 16, 256, 4096, ... samples.

with Ada.Containers.Vectors;
with Kingst;  use Kingst;
with Interfaces;  use Interfaces;

package Server.Captures is

   --  Channels high somewhere, and high everywhere, in a stretch
   type Summary is record
      Any_High : Sample := 0;
      All_High : Sample := Sample'Last;
   end record;

   type Summary_Array is array (Natural range <>) of Summary;

   type Capture is limited private;

   --  Take over Samples (the store frees them) as the capture.
   procedure Set
     (C              : in out Capture;
      Samples        : in out Sample_Array_Access;
      Count          : Natural;
      Rate_Hz        : Unsigned_64;
      Channels       : Channel_Mask;
      Trigger_Sample : Integer);

   procedure Clear (C : in out Capture);

   --  A gated capture is made of segments: stretches of a stream, each
   --  joined to the next in the samples.  An ordinary capture has none,
   --  and is one stretch.
   type Segment is record
      First     : Natural := 0;            --  its first sample
      Last      : Natural := 0;            --  one past its last
      At_Sample : Long_Long_Integer := 0;  --  where First was in the stream
      Start     : Integer := -1;           --  where the start condition was
      Stop      : Integer := -1;           --  the stop condition; -1 if cut off
   end record;

   package Segment_Vectors is new Ada.Containers.Vectors (Positive, Segment);

   --  After Set, which clears them
   procedure Set_Segments (C : in out Capture; List : Segment_Vectors.Vector);
   function Segments (C : Capture) return Segment_Vectors.Vector;
   function Segment_Count (C : Capture) return Natural;

   --  The stretch that holds sample Index: its segment's samples, or the
   --  whole capture; First .. Last - 1
   procedure Stretch_At
     (C : Capture; Index : Natural; First, Last : out Natural);

   --  First .. Last - 1 cut at the joins: pieces each within one stretch
   type Part is record
      First, Last : Natural;
   end record;
   type Part_Array is array (Positive range <>) of Part;
   function Parts (C : Capture; First, Last : Natural) return Part_Array;

   --  Where sample Index was in the stream, in samples from its start
   --  (the index itself in an ordinary capture)
   function Stream_Position (C : Capture; Index : Natural)
     return Long_Long_Integer;

   function Is_Empty (C : Capture) return Boolean;
   function Count (C : Capture) return Natural;
   function Rate (C : Capture) return Unsigned_64;
   function Channels (C : Capture) return Channel_Mask;
   function Trigger_Sample (C : Capture) return Integer;
   function Id (C : Capture) return Natural;   --  counts captures

   --  The samples themselves; valid until the next Set or Clear
   function Samples (C : Capture) return Sample_Array_Access;

   --  Samples First .. Last - 1 summarised in Columns'Length columns of
   --  equal width
   procedure View
     (C       : Capture;
      First   : Natural;
      Last    : Natural;
      Columns : out Summary_Array)
     with Pre => First < Last and then Last <= Count (C)
                 and then Columns'Length <= Last - First;

   --  One channel over samples First .. Last - 1
   type Measurement is record
      High_Samples  : Natural := 0;
      Rising        : Natural := 0;
      Falling       : Natural := 0;
      First_Rise    : Integer := -1;   --  sample of the first rising edge
      Last_Rise     : Integer := -1;
      Min_Period    : Natural := 0;    --  between rising edges; 0 = none
      Max_Period    : Natural := 0;
      Min_High      : Natural := 0;    --  complete high and low pulses
      Max_High      : Natural := 0;
      Min_Low       : Natural := 0;
      Max_Low       : Natural := 0;
      --  For the average frequency: intervals between rising edges, and
      --  the samples they span, added up over the stretches
      Rise_Intervals : Natural := 0;
      Rise_Span      : Natural := 0;
   end record;

   function Measure
     (C     : Capture;
      Ch    : Channel_Index;
      First : Natural;
      Last  : Natural) return Measurement
     with Pre => First < Last and then Last <= Count (C);

   --  The run of channel Ch that holds sample Index: samples First ..
   --  Last - 1 are all at its level.  First or Last is at the end of the
   --  stretch (Stretch_At) if that cuts it short.  Measure, too, keeps
   --  to the stretches: no edge, pulse or period crosses a join.  Quick however long the run is.
   procedure Run_At
     (C     : Capture;
      Ch    : Channel_Index;
      Index : Natural;
      First : out Natural;
      Last  : out Natural)
     with Pre => Index < Count (C);

private

   Levels : constant := 6;   --  blocks of 16 ** 1 .. 16 ** 6 samples

   type Summary_Array_Access is access Summary_Array;
   type Pyramid is array (1 .. Levels) of Summary_Array_Access;

   type Capture is limited record
      Data     : Sample_Array_Access;
      Count    : Natural := 0;
      Rate     : Unsigned_64 := 0;
      Channels : Channel_Mask := 0;
      Trigger  : Integer := -1;
      Id       : Natural := 0;
      Blocks   : Pyramid;
      Segs     : Segment_Vectors.Vector;
   end record;

end Server.Captures;
