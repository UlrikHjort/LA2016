-- ***************************************************************************
--                      Kingst - Run-Length Sample Decoder Body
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

package body Kingst.RLE is

   procedure Start (D : out Decoder; Trigger_Packet : Integer := -1) is
   begin
      D := (others => <>);
      D.Trigger_Packet := Trigger_Packet;
      if Trigger_Packet = 0 then
         D.Trigger_At := 0;
      end if;
   end Start;

   procedure Transfer
     (D      : in out Decoder;
      T      : Byte_Array;
      Output : in out Sample_Array;
      Filled : in out Natural)
   is
      P : Natural := T'First;
   begin
      for Packet in 1 .. Packets_Per_Transfer loop
         declare
            Value : constant Sample :=
              Sample (T (P)) or Shift_Left (Sample (T (P + 1)), 8);
            Count : constant Natural := Natural (T (P + 2));
            Room  : constant Natural :=
              Natural'Min (Count, Output'Length - Filled);
         begin
            for I in 0 .. Room - 1 loop
               Output (Output'First + Filled + I) := Value;
            end loop;
            Filled := Filled + Room;
            D.Samples := D.Samples + Count;
            D.Packets := D.Packets + 1;
            if D.Packets = D.Trigger_Packet then
               D.Trigger_At := D.Samples;
            end if;
            P := P + 3;
         end;
         pragma Unreferenced (Packet);
      end loop;
   end Transfer;

   procedure Feed
     (D      : in out Decoder;
      Data   : Byte_Array;
      Output : in out Sample_Array;
      Filled : in out Natural)
   is
      I : Natural := Data'First;
   begin
      --  Complete a transfer split over the previous call
      if D.Pending_Count > 0 then
         while D.Pending_Count < Transfer_Size and then I <= Data'Last loop
            D.Pending (D.Pending_Count) := Data (I);
            D.Pending_Count := D.Pending_Count + 1;
            I := I + 1;
         end loop;
         if D.Pending_Count < Transfer_Size then
            return;
         end if;
         Transfer (D, D.Pending, Output, Filled);
         D.Pending_Count := 0;
      end if;

      while I + Transfer_Size - 1 <= Data'Last loop
         Transfer (D, Data (I .. I + Transfer_Size - 1), Output, Filled);
         I := I + Transfer_Size;
      end loop;

      while I <= Data'Last loop
         D.Pending (D.Pending_Count) := Data (I);
         D.Pending_Count := D.Pending_Count + 1;
         I := I + 1;
      end loop;
   end Feed;

   function Trigger_Sample (D : Decoder) return Integer is (D.Trigger_At);

end Kingst.RLE;
