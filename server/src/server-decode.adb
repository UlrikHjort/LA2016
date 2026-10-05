-- ***************************************************************************
--              LogicBridge Server - Serial Bus Decoding Body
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

package body Server.Decode is

   use Interfaces;
   use type Kingst.Sample;

   function Digitize
     (Samples     : Kingst.Sample_Array;
      First, Last : Natural;
      Ch          : Kingst.Channel_Index) return Digital
   is
      Bit    : constant Kingst.Sample := Shift_Left (1, Ch);
      Result : Digital;
      Level  : Boolean;
   begin
      Result.Length  := Last - First + 1;
      Result.Initial := (Samples (First) and Bit) /= 0;
      Level := Result.Initial;
      for I in First + 1 .. Last loop
         if ((Samples (I) and Bit) /= 0) /= Level then
            Level := not Level;
            Result.Edges.Append (I - First);
         end if;
      end loop;
      return Result;
   end Digitize;

   --  Number of edges at or before sample I
   function Edges_Upto (Line : Digital; I : Natural) return Natural is
      Lo : Natural := 0;                           --  Edges (1 .. Lo) are <= I
      Hi : Natural := Natural (Line.Edges.Length); --  Edges (Hi + 1 ..) are > I
      M  : Natural;
   begin
      while Lo < Hi loop
         M := (Lo + Hi + 1) / 2;
         if Line.Edges (M) <= I then
            Lo := M;
         else
            Hi := M - 1;
         end if;
      end loop;
      return Lo;
   end Edges_Upto;

   function Level_At (Line : Digital; I : Natural) return Boolean is
     (Line.Initial xor (Edges_Upto (Line, I) mod 2 = 1));

   --  The level after edge K
   function Level_After (Line : Digital; K : Positive) return Boolean is
     (Line.Initial xor (K mod 2 = 1));

   function Before (A, B : Item) return Boolean is (A.First < B.First);
   package Sorting is new Item_Vectors.Generic_Sorting (Before);

   procedure Sort (Items : in out Item_Vectors.Vector) is
   begin
      Sorting.Sort (Items);
   end Sort;

   -- -------------------------------------------------------------------------
   --  UART
   -- -------------------------------------------------------------------------

   procedure Decode_UART
     (Line      : Digital;
      Ch        : Natural;
      Settings  : UART_Settings;
      Items     : in out Item_Vectors.Vector;
      Max_Items : Positive)
   is
      S          : UART_Settings renames Settings;
      Idle       : constant Boolean := not S.Inverted;
      Parity_Bit : constant Natural := (if S.Parity = None then 0 else 1);
      Frame      : constant Long_Float :=
        S.Samples_Per_Bit *
          (Long_Float (1 + S.Data_Bits + Parity_Bit) + S.Stop_Bits);
      N_Edges    : constant Natural := Natural (Line.Edges.Length);
      Synced     : Boolean := False;
      K          : Positive := 1;

      --  Sample in the middle of bit B of the frame starting at E (the
      --  start bit is bit 0)
      function Middle (E : Natural; B : Natural) return Natural is
        (E + Natural (Long_Float'Floor ((Long_Float (B) + 0.5) * S.Samples_Per_Bit)));

      --  The logical bit value (a high line is 1, after inversion)
      function Bit (E : Natural; B : Natural) return Boolean is
        (Level_At (Line, Middle (E, B)) = Idle);
   begin
      while K <= N_Edges and then Natural (Items.Length) < Max_Items loop
         declare
            E : constant Natural := Line.Edges (K);
         begin
            --  A start bit begins where the line leaves idle
            if Level_After (Line, K) /= Idle then
               if not Synced then
                  --  Idle for a whole frame before it, within the capture
                  Synced := Long_Float (E - (if K = 1 then 0 else Line.Edges (K - 1)))
                              >= Frame;
               end if;
               if Synced then
                  exit when Long_Float (E) + Frame > Long_Float (Line.Length);
                  if Bit (E, 0) then
                     --  Back to idle by mid start bit: a glitch
                     K := K + 1;
                  else
                     declare
                        Value : Unsigned_32 := 0;
                        Ones  : Natural := 0;
                        Error : Error_Kind := None;
                        Stop  : constant Natural := 1 + S.Data_Bits + Parity_Bit;
                        Next  : Natural;
                     begin
                        for B in 1 .. S.Data_Bits loop
                           if Bit (E, B) then
                              Ones := Ones + 1;
                              if S.MSB_First then
                                 Value := Value or Shift_Left (1, S.Data_Bits - B);
                              else
                                 Value := Value or Shift_Left (1, B - 1);
                              end if;
                           end if;
                        end loop;
                        if S.Parity /= None then
                           if Bit (E, 1 + S.Data_Bits) then
                              Ones := Ones + 1;
                           end if;
                           if (Ones mod 2 = 0) /= (S.Parity = Even) then
                              Error := Parity;
                           end if;
                        end if;
                        if not Bit (E, Stop)
                          or else (S.Stop_Bits >= 2.0 and then not Bit (E, Stop + 1))
                        then
                           Error := Framing;
                        end if;
                        Items.Append
                          ((Kind  => Data,
                            Line  => Ch,
                            First => E,
                            Last  => Natural'Min
                              (Line.Length - 1,
                               E + Natural (Long_Float'Floor (Frame)) - 1),
                            Value => Value,
                            Error => Error,
                            others => <>));
                        --  The next start bit comes after the middle of
                        --  the (first) stop bit
                        Next := Middle (E, Stop);
                        while K <= N_Edges and then Line.Edges (K) <= Next loop
                           K := K + 1;
                        end loop;
                     end;
                  end if;
               else
                  K := K + 1;
               end if;
            else
               K := K + 1;
            end if;
         end;
      end loop;
   end Decode_UART;

   -- -------------------------------------------------------------------------
   --  I2C
   -- -------------------------------------------------------------------------

   procedure Decode_I2C
     (SCL, SDA  : Digital;
      SDA_Ch    : Natural;
      Items     : in out Item_Vectors.Vector;
      Max_Items : Positive)
   is
      Clock_High  : Boolean := SCL.Initial;
      Data_High   : Boolean := SDA.Initial;
      In_Frame    : Boolean := False;   --  after a start condition
      Pending     : Boolean := False;   --  a bit sampled, SCL still high
      Pending_Bit : Boolean := False;
      Pending_At  : Natural := 0;
      Bits        : Natural := 0;       --  of the byte so far
      Byte        : Unsigned_32 := 0;
      Byte_First  : Natural := 0;
      Is_Address  : Boolean := False;   --  the byte is the first of a frame
      KC          : Positive := 1;      --  next clock and data edges
      KD          : Positive := 1;

      --  A bit completes when SCL falls with no start or stop meanwhile
      procedure Commit (Bit : Boolean; At_Sample, Fall : Natural) is
      begin
         if Bits = 0 then
            Byte_First := At_Sample;
            Byte       := 0;
         end if;
         if Bits < 8 then
            Byte := Shift_Left (Byte, 1) or (if Bit then 1 else 0);
            Bits := Bits + 1;
         else
            --  The ninth bit: low is an acknowledge
            Items.Append
              ((Kind  => (if Is_Address then Address else Data),
                Line  => SDA_Ch,
                First => Byte_First,
                Last  => Fall,
                Value => (if Is_Address then Shift_Right (Byte, 1) else Byte),
                Read  => Is_Address and then (Byte and 1) = 1,
                Ack   => not Bit,
                others => <>));
            Is_Address := False;
            Bits       := 0;
         end if;
      end Commit;
   begin
      while Natural (Items.Length) < Max_Items loop
         declare
            Has_C : constant Boolean := KC <= Natural (SCL.Edges.Length);
            Has_D : constant Boolean := KD <= Natural (SDA.Edges.Length);
         begin
            exit when not Has_C and then not Has_D;
            --  At the same sample, the clock edge first
            if Has_C and then (not Has_D or else SCL.Edges (KC) <= SDA.Edges (KD)) then
               declare
                  E : constant Natural := SCL.Edges (KC);
               begin
                  Clock_High := Level_After (SCL, KC);
                  if Clock_High then
                     if In_Frame then
                        Pending     := True;
                        Pending_Bit := Data_High;
                        Pending_At  := E;
                     end if;
                  elsif Pending then
                     Pending := False;
                     Commit (Pending_Bit, Pending_At, E);
                  end if;
                  KC := KC + 1;
               end;
            else
               declare
                  E : constant Natural := SDA.Edges (KD);
               begin
                  Data_High := Level_After (SDA, KD);
                  if Clock_High then
                     --  SDA changing while SCL is high: start or stop
                     Pending := False;
                     Bits    := 0;
                     Items.Append
                       ((Kind => (if Data_High then Stop else Start),
                         Line => SDA_Ch, First => E, Last => E, others => <>));
                     In_Frame   := not Data_High;
                     Is_Address := In_Frame;
                  end if;
                  KD := KD + 1;
               end;
            end if;
         end;
      end loop;
   end Decode_I2C;

   -- -------------------------------------------------------------------------
   --  SPI
   -- -------------------------------------------------------------------------

   --  The median clock period (from an edge to the next one the same
   --  way), from the first ones.  Periods rather than the gaps between
   --  any two edges, since a clock need not be high as long as it is low:
   --  one made in software may be high for 0.6 us and low for 2 us.
   function Usual_Period (Clock : Digital) return Natural is
      N : constant Natural :=
        Integer'Max (0, Integer'Min (Integer (Clock.Edges.Length) - 2,
                                     100_000));
      type Gap_Array is array (1 .. N) of Natural;
      Gaps : Gap_Array;
      procedure Sort_Gaps is
         --  Counting would do, but a heap sort needs no bound on the gaps
         procedure Sift (Root, Last : Natural) is
            R : Natural := Root;
            C : Natural;
            T : Natural;
         begin
            loop
               C := 2 * R;
               exit when C > Last;
               if C < Last and then Gaps (C + 1) > Gaps (C) then
                  C := C + 1;
               end if;
               exit when Gaps (R) >= Gaps (C);
               T := Gaps (R);
               Gaps (R) := Gaps (C);
               Gaps (C) := T;
               R := C;
            end loop;
         end Sift;
         T : Natural;
      begin
         for Root in reverse 1 .. N / 2 loop
            Sift (Root, N);
         end loop;
         for Last in reverse 2 .. N loop
            T := Gaps (1);
            Gaps (1) := Gaps (Last);
            Gaps (Last) := T;
            Sift (1, Last - 1);
         end loop;
      end Sort_Gaps;
   begin
      if N < 1 then
         return 0;
      end if;
      for I in Gaps'Range loop
         Gaps (I) := Clock.Edges (I + 2) - Clock.Edges (I);
      end loop;
      Sort_Gaps;
      return Gaps ((N + 1) / 2);
   end Usual_Period;

   procedure Decode_SPI
     (Clock, Data  : Digital;
      Chip_Select  : Digital;
      Data_Ch      : Natural;
      Settings     : SPI_Settings;
      Items        : in out Item_Vectors.Vector;
      Max_Items    : Positive;
      Timeout_Used : out Natural)
   is
      S        : SPI_Settings renames Settings;
      Timeout  : constant Natural :=
        (if S.Timeout > 0 then S.Timeout
         else Natural'Max (2, 3 * Usual_Period (Clock) / 2));
      Synced   : Boolean := False;
      Bits     : Natural := 0;
      Word     : Unsigned_32 := 0;
      First    : Natural := 0;
      Previous : Natural := 0;
      Use_CS   : constant Boolean := Chip_Select.Length > 0;
      --  Chip select: its next edge, and whether it has become active
      --  since the last clock edge.  A transfer starts only when chip
      --  select becomes active, so a capture that starts in the middle of
      --  one waits for the next rather than reading its bits as words.
      KS       : Positive := 1;
      Started  : Boolean := False;
   begin
      Timeout_Used := (if Use_CS then 0 else Timeout);
      for K in 1 .. Natural (Clock.Edges.Length) loop
         exit when Natural (Items.Length) >= Max_Items;
         declare
            E : constant Natural := Clock.Edges (K);
         begin
            if Use_CS then
               while KS <= Natural (Chip_Select.Edges.Length)
                 and then Chip_Select.Edges (KS) <= E
               loop
                  if Level_After (Chip_Select, KS) /= S.Select_Low then
                     Started := True;    --  became active
                  else
                     Synced := False;    --  became inactive
                     Started := False;
                  end if;
                  KS := KS + 1;
               end loop;
               if Started then
                  Synced  := True;
                  Bits    := 0;
                  Started := False;
               end if;
            elsif E - Previous > Timeout then
               --  A pause: whatever came before is not part of this word
               Synced := True;
               Bits   := 0;
            end if;
            Previous := E;
            if Synced and then Level_After (Clock, K) = S.Sample_On_Rise then
               declare
                  Bit : constant Boolean := Level_At (Data, E) /= S.Inverted;
               begin
                  if Bits = 0 then
                     First := E;
                     Word  := 0;
                  end if;
                  if Bit then
                     Word := Word or
                       Shift_Left (1, (if S.MSB_First then S.Width - 1 - Bits else Bits));
                  end if;
                  Bits := Bits + 1;
                  if Bits = S.Width then
                     Items.Append
                       ((Kind => Server.Decode.Data, Line => Data_Ch, First => First, Last => E,
                         Value => Word, others => <>));
                     Bits := 0;
                  end if;
               end;
            end if;
         end;
      end loop;
   end Decode_SPI;

   -- -------------------------------------------------------------------------
   --  I2S
   -- -------------------------------------------------------------------------

   procedure Decode_I2S
     (Bit_Clock, Word_Select, Data : Digital;
      Data_Ch   : Natural;
      Settings  : I2S_Settings;
      Items     : in out Item_Vectors.Vector;
      Max_Items : Positive)
   is
      S       : I2S_Settings renames Settings;
      Synced  : Boolean := False;   --  word select has changed once
      Have_WS : Boolean := False;   --  Last_WS is known
      Last_WS : Boolean := False;   --  at the previous sampling edge
      Right   : Boolean := False;   --  the word being read
      Bits    : Natural := 0;
      Word    : Unsigned_32 := 0;
      First   : Natural := 0;

      --  Add the bit at sample E to the word being read
      procedure Take (E : Natural) is
      begin
         if Bits >= S.Width then
            return;
         end if;
         if Bits = 0 then
            First := E;
            Word  := 0;
         end if;
         Word := Shift_Left (Word, 1) or (if Level_At (Data, E) then 1 else 0);
         Bits := Bits + 1;
         if Bits = S.Width then
            Items.Append
              ((Kind => Server.Decode.Data, Line => Data_Ch, First => First,
                Last => E, Value => Word, Right => Right, others => <>));
         end if;
      end Take;
   begin
      for K in 1 .. Natural (Bit_Clock.Edges.Length) loop
         exit when Natural (Items.Length) >= Max_Items;
         if Level_After (Bit_Clock, K) = S.Sample_On_Rise then
            declare
               E  : constant Natural := Bit_Clock.Edges (K);
               WS : constant Boolean := Level_At (Word_Select, E);
            begin
               if Have_WS and then WS /= Last_WS then
                  --  A new word.  In the Philips format this bit is still
                  --  the last one of the word before.
                  if S.Format = Philips and then Synced then
                     Take (E);
                  end if;
                  Synced := True;
                  Right  := WS;
                  Bits   := 0;
                  if S.Format = Left_Justified then
                     Take (E);
                  end if;
               elsif Synced then
                  Take (E);
               end if;
               Last_WS := WS;
               Have_WS := True;
            end;
         end if;
      end loop;
   end Decode_I2S;

   -- -------------------------------------------------------------------------
   --  1-Wire
   -- -------------------------------------------------------------------------

   procedure Decode_One_Wire
     (Line           : Digital;
      Ch             : Natural;
      Samples_Per_Us : Long_Float;
      Items          : in out Item_Vectors.Vector;
      Max_Items      : Positive)
   is
      function Us (Samples : Natural) return Long_Float is
        (Long_Float (Samples) / Samples_Per_Us);

      N      : constant Natural := Natural (Line.Edges.Length);
      K      : Positive := 1;
      Synced : Boolean := False;
      Value  : Unsigned_32 := 0;
      Bits   : Natural := 0;
      First  : Natural := 0;
   begin
      --  Each low pulse: from a falling edge (K) to the rising one (K + 1)
      while K + 1 <= N and then Natural (Items.Length) < Max_Items loop
         if Level_After (Line, K) then
            K := K + 1;          --  a rising edge: the next is a fall
         else
            declare
               Fall  : constant Natural := Line.Edges (K);
               Rise  : constant Natural := Line.Edges (K + 1);
               Width : constant Long_Float := Us (Rise - Fall);
            begin
               if Width >= 380.0 then
                  --  A reset; a device answers by holding the line low
                  --  60 .. 240 us, starting 15 .. 80 us after it
                  declare
                     It : Item := (Kind => Reset, Line => Ch, First => Fall,
                                   Last => Rise, others => <>);
                  begin
                     if K + 3 <= N
                       and then Us (Line.Edges (K + 2) - Rise) in 5.0 .. 80.0
                       and then Us (Line.Edges (K + 3) - Line.Edges (K + 2))
                                  in 50.0 .. 300.0
                     then
                        It.Ack := True;
                        It.Last := Line.Edges (K + 3);
                        K := K + 2;
                     end if;
                     Items.Append (It);
                  end;
                  Synced := True;
                  Bits := 0;
                  Value := 0;
               elsif Synced and then Width <= 150.0 then
                  if Bits = 0 then
                     First := Fall;
                  end if;
                  if Width <= 15.0 then
                     Value := Value or Shift_Left (1, Bits);
                  end if;
                  Bits := Bits + 1;
                  if Bits = 8 then
                     Items.Append ((Kind => Data, Line => Ch, First => First,
                                    Last => Rise, Value => Value,
                                    others => <>));
                     Bits := 0;
                     Value := 0;
                  end if;
               else
                  Bits := 0;     --  neither a slot nor a reset
                  Value := 0;
               end if;
               K := K + 2;
            end;
         end if;
      end loop;
   end Decode_One_Wire;

   -- -------------------------------------------------------------------------
   --  CAN
   -- -------------------------------------------------------------------------

   procedure Decode_CAN
     (Line            : Digital;
      Ch              : Natural;
      Samples_Per_Bit : Long_Float;
      Items           : in out Item_Vectors.Vector;
      Max_Items       : Positive)
   is
      SPB : Long_Float renames Samples_Per_Bit;
      N   : constant Natural := Natural (Line.Edges.Length);
      K   : Positive := 1;

      --  The frame being read: where the current bit starts, and the
      --  stuffing state
      Bit_Start : Long_Float := 0.0;
      Run_Level : Boolean := True;
      Run       : Natural := 0;
      Stuffing  : Boolean := True;
      Failed    : Boolean := False;
      Sum       : Unsigned_16 := 0;     --  the CRC so far
      Edge_K    : Positive := 1;     --  the next edge to look at

      --  The next bit on the wire (stuff bits included), resynchronised
      --  on an edge near its start
      function Wire_Bit return Boolean is
         Nominal : constant Long_Float := Bit_Start;
      begin
         while Edge_K <= N and then Long_Float (Line.Edges.Element (Edge_K)) < Nominal - SPB / 2.0 loop
            Edge_K := Edge_K + 1;
         end loop;
         if Edge_K <= N and then Long_Float (Line.Edges.Element (Edge_K)) <= Nominal + SPB / 2.0 then
            Bit_Start := Long_Float (Line.Edges.Element (Edge_K));
            Edge_K := Edge_K + 1;
         end if;
         declare
            Middle : constant Natural := Natural (Bit_Start + SPB / 2.0);
         begin
            Bit_Start := Bit_Start + SPB;
            if Middle >= Line.Length then
               Failed := True;
               return True;
            end if;
            return Level_At (Line, Middle);
         end;
      end Wire_Bit;

      --  The next bit of the frame, stuff bits taken out; the CRC follows
      --  it while In_CRC
      In_CRC : Boolean := True;

      function Next_Bit return Boolean is
         B : Boolean := Wire_Bit;
      begin
         if Stuffing and then Run = 5 then
            --  A stuff bit, the opposite of the five before
            if B = Run_Level then
               Failed := True;
               return B;
            end if;
            Run_Level := B;
            Run := 1;
            B := Wire_Bit;
         end if;
         if Stuffing then
            if B = Run_Level then
               Run := Run + 1;
            else
               Run_Level := B;
               Run := 1;
            end if;
         end if;
         if In_CRC then
            declare
               Top : constant Boolean := (Sum and 16#4000#) /= 0;
            begin
               Sum := Shift_Left (Sum, 1) and 16#7FFF#;
               if Top /= B then
                  Sum := Sum xor 16#4599#;
               end if;
            end;
         end if;
         return B;
      end Next_Bit;

      function Field (Bits : Natural) return Unsigned_32 is
         V : Unsigned_32 := 0;
      begin
         for I in 1 .. Bits loop
            V := Shift_Left (V, 1) or (if Next_Bit then 1 else 0);
         end loop;
         return V;
      end Field;

      function Here return Natural is (Natural (Bit_Start));
   begin
      while K <= N and then Natural (Items.Length) < Max_Items loop
         declare
            E : constant Natural := Line.Edges.Element (K);
         begin
            --  A start of frame: recessive to dominant after 11 recessive
            --  bits (bus idle)
            if not Level_After (Line, K)
              and then Long_Float (E - (if K = 1 then 0 else Line.Edges.Element (K - 1)))
                         >= 11.0 * SPB - SPB / 2.0
              and then Level_At (Line, (if K = 1 then 0 else Line.Edges.Element (K - 1)))
            then
               Bit_Start := Long_Float (E);
               Edge_K := K;
               Run_Level := True;
               Run := 0;
               Stuffing := True;
               In_CRC := True;
               Failed := False;
               Sum := 0;
               declare
                  SOF_First : constant Natural := E;
                  SOF  : constant Boolean := Next_Bit;
                  Id_First : constant Natural := Here;
                  Ident : Unsigned_32;
                  RTR, IDE, Ext : Boolean := False;
                  DLC  : Unsigned_32;
                  Dlc_First : Natural;
                  Mark : Natural;
                  Expected : Unsigned_16;
               begin
                  pragma Unreferenced (SOF);
                  Items.Append ((Kind => Start, Line => Ch, First => SOF_First,
                                 Last => Here, others => <>));
                  Ident := Field (11);
                  RTR := Next_Bit;          --  or SRR, in an extended frame
                  IDE := Next_Bit;
                  if IDE then
                     Ext := True;
                     Ident := Shift_Left (Ident, 18) or Field (18);
                     RTR := Next_Bit;
                     Mark := Natural (Field (2));   --  r1, r0
                  else
                     Mark := Natural (Field (1));   --  r0
                  end if;
                  pragma Unreferenced (Mark);
                  if not Failed then
                     Items.Append ((Kind => Id, Line => Ch, First => Id_First,
                                    Last => Here, Value => Ident,
                                    Extended => Ext, Remote => RTR,
                                    others => <>));
                  end if;
                  Dlc_First := Here;
                  DLC := Field (4);
                  if not Failed then
                     Items.Append ((Kind => Control, Line => Ch,
                                    First => Dlc_First, Last => Here,
                                    Value => DLC, others => <>));
                  end if;
                  if not RTR then
                     for B in 1 .. Natural'Min (8, Natural (DLC)) loop
                        exit when Failed;
                        declare
                           F : constant Natural := Here;
                           V : constant Unsigned_32 := Field (8);
                        begin
                           Items.Append ((Kind => Data, Line => Ch, First => F,
                                          Last => Here, Value => V,
                                          others => <>));
                        end;
                     end loop;
                  end if;
                  Expected := Sum;
                  In_CRC := False;
                  declare
                     F : constant Natural := Here;
                     V : constant Unsigned_32 := Field (15);
                  begin
                     if Failed then
                        if not Items.Is_Empty then
                           declare
                              Last_Item : Item := Items.Last_Element;
                           begin
                              Last_Item.Error := Stuff;
                              Items.Replace_Element (Items.Last_Index, Last_Item);
                           end;
                        end if;
                     else
                        Items.Append ((Kind => Checksum, Line => Ch, First => F,
                                       Last => Here, Value => V,
                                       Error => (if Unsigned_16 (V) = Expected
                                                 then None else CRC),
                                       others => <>));
                        --  Not stuffed from here: the CRC delimiter, the
                        --  acknowledge slot and its delimiter, 7 bits of
                        --  end of frame
                        Stuffing := False;
                        declare
                           Delimiter : constant Boolean := Next_Bit;
                           A_First   : constant Natural := Here;
                           Acked     : constant Boolean := not Next_Bit;
                           A_Last    : constant Natural := Here;
                           Delim2    : constant Boolean := Next_Bit;
                           E_First   : constant Natural := Here;
                        begin
                           pragma Unreferenced (Delimiter, Delim2);
                           Items.Append ((Kind => Ack_Slot, Line => Ch,
                                          First => A_First, Last => A_Last,
                                          Ack => Acked, others => <>));
                           for B in 1 .. 7 loop
                              if not Next_Bit then
                                 Failed := True;
                              end if;
                           end loop;
                           Items.Append ((Kind => Stop, Line => Ch,
                                          First => E_First, Last => Here,
                                          Error => (if Failed then Framing
                                                    else None),
                                          others => <>));
                        end;
                     end if;
                  end;
               end;
               --  On after the frame
               while K <= N and then Long_Float (Line.Edges.Element (K)) < Bit_Start loop
                  K := K + 1;
               end loop;
            else
               K := K + 1;
            end if;
         end;
      end loop;
   end Decode_CAN;

   -- -------------------------------------------------------------------------
   --  WS2812
   -- -------------------------------------------------------------------------

   procedure Decode_WS2812
     (Line           : Digital;
      Ch             : Natural;
      Samples_Per_Us : Long_Float;
      RGB_Order      : Boolean;
      Items          : in out Item_Vectors.Vector;
      Max_Items      : Positive)
   is
      function Us (Samples : Natural) return Long_Float is
        (Long_Float (Samples) / Samples_Per_Us);

      N      : constant Natural := Natural (Line.Edges.Length);
      K      : Positive := 1;
      Synced : Boolean := False;
      Value  : Unsigned_32 := 0;
      Bits   : Natural := 0;
      First  : Natural := 0;
      Position : Natural := 0;    --  the LED's place in the chain
   begin
      --  Each bit: a high, from a rising edge (K) to the falling one
      while K <= N and then Natural (Items.Length) < Max_Items loop
         if not Level_After (Line, K) then
            K := K + 1;
         else
            declare
               Rise : constant Natural := Line.Edges.Element (K);
               Low_Before : constant Long_Float :=
                 Us (Rise - (if K = 1 then 0 else Line.Edges.Element (K - 1)));
            begin
               --  A latch before it: the chain starts again
               if Low_Before >= 50.0 and then (K > 1 or else not Line.Initial) then
                  if Synced then
                     --  The latch: the first 50 us of the low, which make it one
                     declare
                        Low : constant Natural :=
                          (if K = 1 then 0 else Line.Edges.Element (K - 1));
                     begin
                        Items.Append ((Kind => Reset, Line => Ch, First => Low,
                                       Last => Natural'Min
                                         (Rise, Low + Natural (50.0 * Samples_Per_Us)),
                                       others => <>));
                     end;
                  end if;
                  Synced := True;
                  Bits := 0;
                  Value := 0;
                  Position := 0;
               end if;
               exit when K + 1 > N;
               declare
                  High : constant Long_Float := Us (Line.Edges.Element (K + 1) - Rise);
               begin
                  if Synced and then High <= 5.0 then
                     if Bits = 0 then
                        First := Rise;
                     end if;
                     Value := Shift_Left (Value, 1) or (if High > 0.6 then 1 else 0);
                     Bits := Bits + 1;
                     if Bits = 24 then
                        declare
                           A : constant Unsigned_32 := Shift_Right (Value, 16);
                           B : constant Unsigned_32 := Shift_Right (Value, 8) and 16#FF#;
                           C : constant Unsigned_32 := Value and 16#FF#;
                           --  The colour as RRGGBB; the wire sends GRB
                           RGB : constant Unsigned_32 :=
                             (if RGB_Order then Value
                              else Shift_Left (B, 16) or Shift_Left (A, 8) or C);
                           --  To the end of the last bit's low, not into a
                           --  latch after it
                           Fall : constant Natural := Line.Edges.Element (K + 1);
                           Last : constant Natural :=
                             (if K + 2 <= N
                              then Natural'Min (Line.Edges.Element (K + 2),
                                                Fall + Natural (0.6 * Samples_Per_Us))
                              else Fall);
                        begin
                           Items.Append ((Kind => Led, Line => Ch, First => First,
                                          Last => Last, Value => RGB,
                                          Index => Position, others => <>));
                        end;
                        Position := Position + 1;
                        Bits := 0;
                        Value := 0;
                     end if;
                  elsif Synced then
                     Synced := False;   --  not a bit: wait for the next latch
                  end if;
               end;
               K := K + 2;
            end;
         end if;
      end loop;
   end Decode_WS2812;

end Server.Decode;
