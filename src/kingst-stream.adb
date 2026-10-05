-- ***************************************************************************
--                      Kingst - Streaming Sample Decoder Body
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

package body Kingst.Stream is

   procedure Start
     (D : out Decoder; Enabled : Channel_Mask; Skip_Rounds : Natural := 0) is
   begin
      D := (others => <>);
      D.Skip := Skip_Rounds;
      for Ch in Channel_Index loop
         if (Enabled and Shift_Left (1, Ch)) /= 0 then
            D.Masks (D.Count) := Shift_Left (1, Ch);
            D.Count := D.Count + 1;
         end if;
      end loop;
   end Start;

   procedure Word (D      : in out Decoder;
                   Value  : Unsigned_16;
                   Output : in out Sample_Array;
                   Filled : in out Natural)
   is
      Mask : constant Channel_Mask := D.Masks (D.Channel);
   begin
      for Bit in 0 .. 15 loop
         if (Value and Shift_Left (1, Bit)) /= 0 then
            D.Round (Bit) := D.Round (Bit) or Mask;
         end if;
      end loop;

      D.Channel := D.Channel + 1;
      if D.Channel = D.Count and then D.Skip > 0 then
         D.Skip := D.Skip - 1;
         D.Round := (others => 0);
         D.Channel := 0;
      elsif D.Channel = D.Count then
         for Bit in 0 .. 15 loop
            if Filled < Output'Length then
               Output (Output'First + Filled) := D.Round (Bit);
               Filled := Filled + 1;
            end if;
         end loop;
         D.Round := (others => 0);
         D.Channel := 0;
      end if;
   end Word;

   procedure Feed
     (D      : in out Decoder;
      Data   : Byte_Array;
      Output : in out Sample_Array;
      Filled : in out Natural)
   is
      I : Natural := Data'First;
   begin
      if D.Count = 0 then
         return;
      end if;
      if D.Have_Low and then Data'Length > 0 then
         Word (D, Unsigned_16 (D.Low_Byte)
                  or Shift_Left (Unsigned_16 (Data (I)), 8),
               Output, Filled);
         D.Have_Low := False;
         I := I + 1;
      end if;
      while I + 1 <= Data'Last loop
         Word (D, Unsigned_16 (Data (I))
                  or Shift_Left (Unsigned_16 (Data (I + 1)), 8),
               Output, Filled);
         I := I + 2;
      end loop;
      if I = Data'Last then
         D.Low_Byte := Data (I);
         D.Have_Low := True;
      end if;
   end Feed;

   function Bytes_For
     (Samples : Natural; Enabled : Channel_Mask) return Natural
   is
      Rounds : constant Natural := (Samples + 15) / 16;
   begin
      return Rounds * 2 * Channel_Count (Enabled);
   end Bytes_For;

end Kingst.Stream;
