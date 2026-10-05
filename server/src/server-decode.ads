-- ***************************************************************************
--          LogicBridge Server - Serial Bus Decoding Specification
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

--  Decoding of UART, I2C, SPI, I2S, 1-Wire, CAN and WS2812 traffic from
--  a capture, for the server's "decode" request.
--
--  A channel of the capture is first reduced to its edges (Digitize),
--  then decoded into items: bytes or words, and for I2C also start and
--  stop conditions.  Sample numbers are counted from the first sample
--  digitized.
--
--  Decoding starts where the bus is known to be idle, so that a capture
--  starting in the middle of a frame does not produce a wrong one: a UART
--  line must have been idle for a whole frame, and an SPI clock quiet for
--  longer than the timeout, before the first item.  I2C starts at the
--  first start condition.

with Ada.Containers.Vectors;
with Interfaces;

with Kingst;

package Server.Decode is

   package Index_Vectors is new Ada.Containers.Vectors (Positive, Natural);

   --  A line as logic levels: the level of sample 0, and the samples at
   --  which it changes (each the first sample at the new level), in order
   type Digital is record
      Length  : Natural := 0;
      Initial : Boolean := False;
      Edges   : Index_Vectors.Vector;
   end record;

   --  Channel Ch of samples First .. Last
   function Digitize
     (Samples     : Kingst.Sample_Array;
      First, Last : Natural;
      Ch          : Kingst.Channel_Index) return Digital;

   --  The level of sample I
   function Level_At (Line : Digital; I : Natural) return Boolean;

   -- -------------------------------------------------------------------------

   --  Reset: a 1-Wire reset (Ack: a device answered) or a WS2812 latch;
   --  Id, Control (the length), Checksum and Ack_Slot: CAN fields; Led: a
   --  WS2812 colour
   type Item_Kind  is (Start, Stop, Address, Data,
                       Reset, Id, Control, Checksum, Ack_Slot, Led);
   type Error_Kind is (None, Parity, Framing, Stuff, CRC, Timing);

   type Item is record
      Kind  : Item_Kind;
      Line  : Natural  := 0;        --  channel carrying the data
      First : Natural  := 0;        --  samples covered
      Last  : Natural  := 0;
      Value : Interfaces.Unsigned_32 := 0;   --  I2C address: 7 bits
      Read  : Boolean := False;     --  I2C address: R/W bit set
      Ack   : Boolean := False;     --  I2C address or data: acknowledged
      Error : Error_Kind := None;   --  UART
      Right : Boolean := False;     --  I2S: the right channel's word
      Extended : Boolean := False;  --  CAN identifier: 29 bits
      Remote   : Boolean := False;  --  CAN identifier: a remote frame
      Index    : Natural := 0;      --  WS2812: the LED's place in the chain
   end record;

   package Item_Vectors is new Ada.Containers.Vectors (Positive, Item);

   --  Items in order of their first sample
   procedure Sort (Items : in out Item_Vectors.Vector);

   --  Decoders append to Items until it holds Max_Items

   type Parity_Kind is (None, Even, Odd);

   type UART_Settings is record
      Samples_Per_Bit : Long_Float;
      Data_Bits       : Positive range 5 .. 9 := 8;
      Parity          : Parity_Kind := None;
      Stop_Bits       : Long_Float  := 1.0;     --  1.0, 1.5 or 2.0
      Inverted        : Boolean     := False;   --  idle low
      MSB_First       : Boolean     := False;
   end record;

   --  Fewer samples per bit cannot place the bits reliably
   Min_Samples_Per_Bit : constant := 4.0;

   procedure Decode_UART
     (Line      : Digital;
      Ch        : Natural;
      Settings  : UART_Settings;
      Items     : in out Item_Vectors.Vector;
      Max_Items : Positive);

   --  Start and stop conditions, addresses (7-bit) and data bytes
   procedure Decode_I2C
     (SCL, SDA  : Digital;
      SDA_Ch    : Natural;
      Items     : in out Item_Vectors.Vector;
      Max_Items : Positive);

   type SPI_Settings is record
      Sample_On_Rise : Boolean  := True;    --  data valid on the rising edge
      Width          : Positive range 4 .. 32 := 8;
      MSB_First      : Boolean  := True;
      Inverted       : Boolean  := False;   --  data active low
      Timeout        : Natural  := 0;       --  samples; 0 = automatic
      Select_Low     : Boolean  := True;    --  chip select active low
   end record;

   --  Words of Width bits.  A pause between clock edges longer than the
   --  timeout ends a word; the automatic timeout is one and a half times
   --  the usual clock period, returned as Timeout_Used.
   --
   --  With a Chip_Select line (one of Length > 0), words start when it
   --  becomes active, and clock edges while it is inactive are ignored;
   --  the timeout is not used.
   procedure Decode_SPI
     (Clock, Data  : Digital;
      Chip_Select  : Digital;
      Data_Ch      : Natural;
      Settings     : SPI_Settings;
      Items        : in out Item_Vectors.Vector;
      Max_Items    : Positive;
      Timeout_Used : out Natural);

   --  I2S: Philips (the word starts one bit clock after the word select
   --  changes) or left justified (it starts with the change)
   type I2S_Format is (Philips, Left_Justified);

   type I2S_Settings is record
      Width          : Positive range 4 .. 32 := 16;
      Format         : I2S_Format := Philips;
      Sample_On_Rise : Boolean := True;    --  data valid on the rising edge
   end record;

   --  Words of Width bits, MSB first, each the left channel's (word
   --  select low) or the right's (high).  Bits beyond Width in a slot are
   --  ignored.  Decoding starts at the first change of word select.
   procedure Decode_I2S
     (Bit_Clock, Word_Select, Data : Digital;
      Data_Ch   : Natural;
      Settings  : I2S_Settings;
      Items     : in out Item_Vectors.Vector;
      Max_Items : Positive);

   --  1-Wire at standard speed, by the width of each low pulse: a reset
   --  (over 380 us) and the device's presence after it, then time slots,
   --  a short low (up to 15 us) being 1 and a longer one 0, eight to a
   --  byte, lowest bit first.  Reads and writes look the same on the
   --  wire.  Decoding starts at the first reset.
   procedure Decode_One_Wire
     (Line           : Digital;
      Ch             : Natural;
      Samples_Per_Us : Long_Float;
      Items          : in out Item_Vectors.Vector;
      Max_Items      : Positive);

   --  CAN frames, as on the controller's RX or TX pin (high recessive):
   --  start of frame, the identifier (11 or 29 bits), the length, the
   --  data, the CRC (checked), the acknowledge slot and the end of
   --  frame.  Stuff bits are taken out; a sixth equal bit is a stuff
   --  error, which ends the frame.  Decoding starts after 11 recessive
   --  bits.
   procedure Decode_CAN
     (Line            : Digital;
      Ch              : Natural;
      Samples_Per_Bit : Long_Float;
      Items           : in out Item_Vectors.Vector;
      Max_Items       : Positive);

   --  WS2812 ("NeoPixel") LEDs: 24 bits each, a high of up to 0.6 us
   --  being 0 and a longer one 1; Value is the colour as 16#RRGGBB#, from
   --  the wire's order (GRB, or RGB).  A low of 50 us or more latches the
   --  colours and starts the chain again; decoding starts at the first.
   procedure Decode_WS2812
     (Line           : Digital;
      Ch             : Natural;
      Samples_Per_Us : Long_Float;
      RGB_Order      : Boolean;
      Items          : in out Item_Vectors.Vector;
      Max_Items      : Positive);

end Server.Decode;
