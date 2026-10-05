-- ***************************************************************************
--                      Kingst - VCD Writer Specification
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

--  Writes a capture as a Value Change Dump, which GTKWave, PulseView
--  and most simulators read.  Only the enabled channels are written,
--  and only when they change.

with Ada.Strings.Unbounded;  use Ada.Strings.Unbounded;

package Kingst.VCD is

   --  Names for the channels; one that is empty is D0 .. D15
   type Name_List is array (Channel_Index) of Unbounded_String;
   No_Names : constant Name_List := (others => Null_Unbounded_String);

   procedure Write
     (File_Name : String;
      Samples   : Sample_Array;
      Rate_Hz   : Unsigned_64;
      Channels  : Channel_Mask;
      Names     : Name_List := No_Names;
      Position  : access function (Index : Natural) return Long_Long_Integer
        := null);
   --  Position, if given, tells when each sample (its index in Samples,
   --  from 0) was, in samples from the start: for captures with gaps

end Kingst.VCD;
