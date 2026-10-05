-- ***************************************************************************
--                      Kingst - Logic Analyzer Root Body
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

package body Kingst is

   function Channel_Count (Mask : Channel_Mask) return Natural is
      Count : Natural := 0;
   begin
      for Ch in Channel_Index loop
         if (Mask and Shift_Left (1, Ch)) /= 0 then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end Channel_Count;

   function Find_Model (Magic, Magic2 : Unsigned_8) return Natural is
   begin
      for I in Models'Range loop
         if Models (I).Magic = Magic
           and then (Models (I).Magic2 = 0 or else Models (I).Magic2 = Magic2)
         then
            return I;
         end if;
      end loop;
      return 0;
   end Find_Model;

end Kingst;
