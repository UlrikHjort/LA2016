-- ***************************************************************************
--                      LogicBridge Server - Capture Store Body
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

with Ada.Unchecked_Deallocation;

package body Server.Captures is

   procedure Free is new Ada.Unchecked_Deallocation
     (Summary_Array, Summary_Array_Access);

   function "+" (L, R : Summary) return Summary is
     ((L.Any_High or R.Any_High, L.All_High and R.All_High));

   function Block_Size (Level : Natural) return Natural is (16 ** Level);

   procedure Clear (C : in out Capture) is
   begin
      Free (C.Data);
      for L of C.Blocks loop
         Free (L);
      end loop;
      C.Count := 0;
      C.Trigger := -1;
      C.Segs.Clear;
   end Clear;

   procedure Set_Segments (C : in out Capture; List : Segment_Vectors.Vector)
   is
   begin
      C.Segs := List;
   end Set_Segments;

   function Segments (C : Capture) return Segment_Vectors.Vector is (C.Segs);

   function Segment_Count (C : Capture) return Natural is
     (Natural (C.Segs.Length));

   --  The segment that holds Index, by halving; 0 if there are none
   function Segment_Of (C : Capture; Index : Natural) return Natural is
      Lo : Positive := 1;
      Hi : Natural := Natural (C.Segs.Length);
   begin
      if Hi = 0 then
         return 0;
      end if;
      while Lo < Hi loop
         declare
            Mid : constant Positive := (Lo + Hi + 1) / 2;
         begin
            if C.Segs (Mid).First <= Index then
               Lo := Mid;
            else
               Hi := Mid - 1;
            end if;
         end;
      end loop;
      return Lo;
   end Segment_Of;

   procedure Stretch_At
     (C : Capture; Index : Natural; First, Last : out Natural)
   is
      K : constant Natural := Segment_Of (C, Index);
   begin
      if K = 0 then
         First := 0;
         Last := C.Count;
      else
         First := C.Segs (K).First;
         Last := C.Segs (K).Last;
      end if;
   end Stretch_At;

   function Parts (C : Capture; First, Last : Natural) return Part_Array is
      Result : Part_Array (1 .. Natural (C.Segs.Length) + 1);
      N      : Natural := 0;
      P      : Natural := First;
      S_First, S_Last : Natural;
   begin
      while P < Last loop
         Stretch_At (C, P, S_First, S_Last);
         N := N + 1;
         Result (N) := (P, Natural'Min (Last, S_Last));
         P := Result (N).Last;
      end loop;
      return Result (1 .. N);
   end Parts;

   function Stream_Position (C : Capture; Index : Natural)
     return Long_Long_Integer
   is
      K : constant Natural := Segment_Of (C, Index);
   begin
      if K = 0 then
         return Long_Long_Integer (Index);
      end if;
      return C.Segs (K).At_Sample
        + Long_Long_Integer (Index - C.Segs (K).First);
   end Stream_Position;

   procedure Set
     (C              : in out Capture;
      Samples        : in out Sample_Array_Access;
      Count          : Natural;
      Rate_Hz        : Unsigned_64;
      Channels       : Channel_Mask;
      Trigger_Sample : Integer)
   is
   begin
      Clear (C);
      C.Data := Samples;
      Samples := null;
      C.Count := Count;
      C.Rate := Rate_Hz;
      C.Channels := Channels;
      C.Trigger := Trigger_Sample;
      C.Id := C.Id + 1;

      --  Each level summarises 16 blocks of the one below; a partial
      --  block at the end summarises what there is
      for L in 1 .. Levels loop
         declare
            N : constant Natural :=
              (Count + Block_Size (L) - 1) / Block_Size (L);
         begin
            exit when N = 0;
            C.Blocks (L) := new Summary_Array (0 .. N - 1);
            for B in 0 .. N - 1 loop
               declare
                  S : Summary;
               begin
                  if L = 1 then
                     for I in 16 * B .. Natural'Min (16 * B + 15, Count - 1)
                     loop
                        S.Any_High := S.Any_High or C.Data (I);
                        S.All_High := S.All_High and C.Data (I);
                     end loop;
                  else
                     for I in 16 * B .. Natural'Min
                       (16 * B + 15, C.Blocks (L - 1)'Last)
                     loop
                        S := S + C.Blocks (L - 1) (I);
                     end loop;
                  end if;
                  C.Blocks (L) (B) := S;
               end;
            end loop;
         end;
      end loop;
   end Set;

   function Is_Empty (C : Capture) return Boolean is (C.Count = 0);
   function Count (C : Capture) return Natural is (C.Count);
   function Rate (C : Capture) return Unsigned_64 is (C.Rate);
   function Channels (C : Capture) return Channel_Mask is (C.Channels);
   function Trigger_Sample (C : Capture) return Integer is (C.Trigger);
   function Id (C : Capture) return Natural is (C.Id);
   function Samples (C : Capture) return Sample_Array_Access is (C.Data);

   --  Samples A .. B - 1, using blocks of Level and below
   function Scan (C : Capture; Level : Natural; A, B : Natural)
     return Summary
   is
      S : Summary;
   begin
      if A >= B then
         return S;
      elsif Level = 0 then
         for I in A .. B - 1 loop
            S.Any_High := S.Any_High or C.Data (I);
            S.All_High := S.All_High and C.Data (I);
         end loop;
         return S;
      end if;

      declare
         Size : constant Natural := Block_Size (Level);
         FA   : constant Natural := (A + Size - 1) / Size;   --  whole
         FB   : constant Natural := B / Size;                --  blocks
      begin
         if FA >= FB or else C.Blocks (Level) = null then
            return Scan (C, Level - 1, A, B);
         end if;
         S := Scan (C, Level - 1, A, FA * Size)
              + Scan (C, Level - 1, FB * Size, B);
         for K in FA .. FB - 1 loop
            S := S + C.Blocks (Level) (K);
         end loop;
         return S;
      end;
   end Scan;

   procedure View
     (C       : Capture;
      First   : Natural;
      Last    : Natural;
      Columns : out Summary_Array)
   is
      Span  : constant Long_Long_Integer := Long_Long_Integer (Last - First);
      Width : constant Long_Long_Integer := Long_Long_Integer (Columns'Length);
      Level : Natural := 0;
   begin
      --  The coarsest blocks that still fit in a column
      while Level < Levels
        and then Long_Long_Integer (Block_Size (Level + 1)) <= Span / Width
      loop
         Level := Level + 1;
      end loop;

      for J in 0 .. Columns'Length - 1 loop
         declare
            A : constant Natural :=
              First + Natural (Long_Long_Integer (J) * Span / Width);
            B : constant Natural :=
              First + Natural (Long_Long_Integer (J + 1) * Span / Width);
         begin
            Columns (Columns'First + J) := Scan (C, Level, A, B);
         end;
      end loop;
   end View;

   function Measure_Part
     (C     : Capture;
      Ch    : Channel_Index;
      First : Natural;
      Last  : Natural) return Measurement
   is
      Bit      : constant Sample := Shift_Left (1, Ch);
      M        : Measurement;
      Level    : Boolean := (C.Data (First) and Bit) /= 0;
      Changed  : Integer := -1;   --  sample of the last edge

      procedure Pulse (Min, Max : in out Natural; Length : Natural) is
      begin
         if Min = 0 or else Length < Min then
            Min := Length;
         end if;
         Max := Natural'Max (Max, Length);
      end Pulse;
   begin
      for I in First .. Last - 1 loop
         declare
            High : constant Boolean := (C.Data (I) and Bit) /= 0;
         begin
            if High then
               M.High_Samples := M.High_Samples + 1;
            end if;
            if High /= Level then
               if High then
                  M.Rising := M.Rising + 1;
                  if M.Last_Rise >= 0 then
                     Pulse (M.Min_Period, M.Max_Period, I - M.Last_Rise);
                  else
                     M.First_Rise := I;
                  end if;
                  M.Last_Rise := I;
                  if Changed >= 0 then
                     Pulse (M.Min_Low, M.Max_Low, I - Changed);
                  end if;
               else
                  M.Falling := M.Falling + 1;
                  if Changed >= 0 then
                     Pulse (M.Min_High, M.Max_High, I - Changed);
                  end if;
               end if;
               Changed := I;
               Level := High;
            end if;
         end;
      end loop;
      if M.Rising >= 2 then
         M.Rise_Intervals := M.Rising - 1;
         M.Rise_Span := M.Last_Rise - M.First_Rise;
      end if;
      return M;
   end Measure_Part;

   function Measure
     (C     : Capture;
      Ch    : Channel_Index;
      First : Natural;
      Last  : Natural) return Measurement
   is
      M : Measurement;

      procedure Least (Into : in out Natural; Value : Natural) is
      begin
         if Value > 0 and then (Into = 0 or else Value < Into) then
            Into := Value;
         end if;
      end Least;
   begin
      for P of Parts (C, First, Last) loop
         declare
            Part_M : constant Measurement := Measure_Part (C, Ch, P.First, P.Last);
         begin
            M.High_Samples := M.High_Samples + Part_M.High_Samples;
            M.Rising := M.Rising + Part_M.Rising;
            M.Falling := M.Falling + Part_M.Falling;
            if M.First_Rise < 0 then
               M.First_Rise := Part_M.First_Rise;
            end if;
            if Part_M.Last_Rise >= 0 then
               M.Last_Rise := Part_M.Last_Rise;
            end if;
            Least (M.Min_Period, Part_M.Min_Period);
            Least (M.Min_High, Part_M.Min_High);
            Least (M.Min_Low, Part_M.Min_Low);
            M.Max_Period := Natural'Max (M.Max_Period, Part_M.Max_Period);
            M.Max_High := Natural'Max (M.Max_High, Part_M.Max_High);
            M.Max_Low := Natural'Max (M.Max_Low, Part_M.Max_Low);
            M.Rise_Intervals := M.Rise_Intervals + Part_M.Rise_Intervals;
            M.Rise_Span := M.Rise_Span + Part_M.Rise_Span;
         end;
      end loop;
      return M;
   end Measure;

   procedure Run_At
     (C     : Capture;
      Ch    : Channel_Index;
      Index : Natural;
      First : out Natural;
      Last  : out Natural)
   is
      Bit  : constant Sample := Shift_Left (1, Ch);
      High : constant Boolean := (C.Data (Index) and Bit) /= 0;

      --  Whether block K of Level is all at the run's level
      function Uniform (Level : Positive; K : Natural) return Boolean is
        (if High then (C.Blocks (Level) (K).All_High and Bit) /= 0
         else (C.Blocks (Level) (K).Any_High and Bit) = 0);

      P       : Natural;
      Skipped : Boolean;
   begin
      --  Forwards: whole blocks that are all at the level are stepped
      --  over, the largest that starts here first
      P := Index + 1;
      while P < C.Count loop
         Skipped := False;
         for Level in reverse 1 .. Levels loop
            declare
               Size : constant Natural := Block_Size (Level);
            begin
               if P mod Size = 0 and then P + Size <= C.Count
                 and then C.Blocks (Level) /= null
                 and then Uniform (Level, P / Size)
               then
                  P := P + Size;
                  Skipped := True;
                  exit;
               end if;
            end;
         end loop;
         if not Skipped then
            exit when ((C.Data (P) and Bit) /= 0) /= High;
            P := P + 1;
         end if;
      end loop;
      Last := P;

      --  Backwards: P is the first sample known to be in the run
      P := Index;
      while P > 0 loop
         Skipped := False;
         for Level in reverse 1 .. Levels loop
            declare
               Size : constant Natural := Block_Size (Level);
            begin
               if P mod Size = 0 and then P >= Size
                 and then C.Blocks (Level) /= null
                 and then Uniform (Level, P / Size - 1)
               then
                  P := P - Size;
                  Skipped := True;
                  exit;
               end if;
            end;
         end loop;
         if not Skipped then
            exit when ((C.Data (P - 1) and Bit) /= 0) /= High;
            P := P - 1;
         end if;
      end loop;
      First := P;

      --  Not across a join
      declare
         S_First, S_Last : Natural;
      begin
         Stretch_At (C, Index, S_First, S_Last);
         First := Natural'Max (First, S_First);
         Last := Natural'Min (Last, S_Last);
      end;
   end Run_At;

end Server.Captures;
