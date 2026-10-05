-- ***************************************************************************
--                      LogicBridge Server - Decode Requests Body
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

with Server.Wire;  use Server.Wire;

package body Server.Decode_Request is

   use Server.Decode;
   use Kingst;

   function Optional_Integer
     (Request : JSON_Value; Name : String; Default : Integer) return Integer
   is (if Has_Field (Request, Name) then Integer_Field (Request, Name)
       else Default);

   function Optional_Number
     (Request : JSON_Value; Name : String; Default : Float) return Float
   is (if Has_Field (Request, Name) then Number_Field (Request, Name)
       else Default);

   function Optional_Boolean
     (Request : JSON_Value; Name : String; Default : Boolean) return Boolean
   is (if Has_Field (Request, Name) then Boolean_Field (Request, Name)
       else Default);

   function Channel_Field
     (Request : JSON_Value; Name : String) return Channel_Index
   is
      Ch : constant Integer := Integer_Field (Request, Name);
   begin
      if Ch not in Channel_Index then
         raise Request_Error with Name & " must be a channel, 0 .. 15";
      end if;
      return Ch;
   end Channel_Field;

   procedure Decode
     (Request      : JSON_Value;
      Samples      : Kingst.Sample_Array;
      First, Last  : Natural;
      Rate         : Unsigned_64;
      Items        : in out Server.Decode.Item_Vectors.Vector;
      Max_Items    : Positive;
      Timeout_Used : out Integer)
   is
      Protocol : constant String := String_Field (Request, "protocol");
   begin
      Timeout_Used := -1;
         if Protocol = "uart" then
            declare
               Ch   : constant Channel_Index := Channel_Field (Request, "ch");
               Baud : constant Float := Number_Field (Request, "baud");
               Parity : constant String :=
                 (if Has_Field (Request, "parity")
                  then String_Field (Request, "parity") else "none");
               Settings : UART_Settings;
            begin
               if Baud <= 0.0 then
                  raise Request_Error with "baud must be positive";
               end if;
               Settings.Samples_Per_Bit := Long_Float
                 (Float (Rate) / Baud);
               if Settings.Samples_Per_Bit < Min_Samples_Per_Bit then
                  raise Request_Error with
                    "sample rate too low for this baud rate";
               end if;
               Settings.Data_Bits := Optional_Integer (Request, "bits", 8);
               Settings.Parity :=
                 (if Parity = "even" then Even
                  elsif Parity = "odd" then Odd
                  elsif Parity = "none" then None
                  else raise Request_Error with
                    "parity must be none, even or odd");
               Settings.Stop_Bits := Long_Float
                 (Optional_Number (Request, "stop", 1.0));
               Settings.Inverted :=
                 Optional_Boolean (Request, "inverted", False);
               Settings.MSB_First :=
                 Optional_Boolean (Request, "msb_first", False);
               Decode_UART (Digitize (Samples, First, Last - 1, Ch), Ch,
                            Settings, Items, Max_Items);
            end;

         elsif Protocol = "i2c" then
            declare
               SCL : constant Channel_Index := Channel_Field (Request, "scl");
               SDA : constant Channel_Index := Channel_Field (Request, "sda");
            begin
               Decode_I2C (Digitize (Samples, First, Last - 1, SCL),
                           Digitize (Samples, First, Last - 1, SDA),
                           SDA, Items, Max_Items);
            end;

         elsif Protocol = "spi" then
            declare
               Clk  : constant Channel_Index := Channel_Field (Request, "clk");
               Data : constant Channel_Index :=
                 Channel_Field (Request, "data");
               Settings : SPI_Settings;
               Used     : Natural;
            begin
               Settings.Sample_On_Rise :=
                 not Has_Field (Request, "edge")
                 or else String_Field (Request, "edge") /= "falling";
               Settings.Width := Optional_Integer (Request, "width", 8);
               Settings.MSB_First :=
                 Optional_Boolean (Request, "msb_first", True);
               Settings.Inverted :=
                 Optional_Boolean (Request, "inverted", False);
               Settings.Timeout := Optional_Integer (Request, "timeout", 0);
               Settings.Select_Low :=
                 not Has_Field (Request, "cs_active")
                 or else String_Field (Request, "cs_active") /= "high";
               Decode_SPI
                 (Digitize (Samples, First, Last - 1, Clk),
                  Digitize (Samples, First, Last - 1, Data),
                  (if Has_Field (Request, "cs")
                   then Digitize (Samples, First, Last - 1,
                                  Channel_Field (Request, "cs"))
                   else (others => <>)),
                  Data, Settings, Items, Max_Items, Used);
               Timeout_Used := Used;
            end;
         elsif Protocol = "i2s" then
            declare
               BCLK : constant Channel_Index := Channel_Field (Request, "bclk");
               WS   : constant Channel_Index := Channel_Field (Request, "ws");
               Data : constant Channel_Index :=
                 Channel_Field (Request, "data");
               Settings : I2S_Settings;
               Format   : constant String :=
                 (if Has_Field (Request, "format")
                  then String_Field (Request, "format") else "i2s");
            begin
               declare
                  Width : constant Integer :=
                    Optional_Integer (Request, "width", 16);
               begin
                  if Width not in 4 .. 32 then
                     raise Request_Error with "width must be 4 .. 32";
                  end if;
                  Settings.Width := Width;
               end;
               Settings.Format :=
                 (if Format = "i2s" then Philips
                  elsif Format = "left" then Left_Justified
                  else raise Request_Error with
                    "format must be i2s or left");
               Settings.Sample_On_Rise :=
                 not Has_Field (Request, "edge")
                 or else String_Field (Request, "edge") /= "falling";
               Decode_I2S (Digitize (Samples, First, Last - 1, BCLK),
                           Digitize (Samples, First, Last - 1, WS),
                           Digitize (Samples, First, Last - 1, Data),
                           Data, Settings, Items, Max_Items);
            end;
         elsif Protocol = "onewire" then
            declare
               Ch : constant Channel_Index := Channel_Field (Request, "ch");
               Per_Us : constant Long_Float :=
                 Long_Float (Rate) / 1.0E6;
            begin
               if Per_Us < 0.5 then
                  raise Request_Error with
                    "1-Wire needs a sample rate of 500 kHz or more";
               end if;
               Decode_One_Wire (Digitize (Samples, First, Last - 1, Ch), Ch,
                                Per_Us, Items, Max_Items);
            end;
         elsif Protocol = "can" then
            declare
               Ch : constant Channel_Index := Channel_Field (Request, "ch");
               Bitrate : constant Float :=
                 Optional_Number (Request, "bitrate", 500_000.0);
               Per_Bit : Long_Float;
            begin
               if Bitrate <= 0.0 then
                  raise Request_Error with "bitrate must be positive";
               end if;
               Per_Bit := Long_Float
                 (Float (Rate) / Bitrate);
               if Per_Bit < Min_Samples_Per_Bit then
                  raise Request_Error with
                    "the sample rate must be at least 4 times the bit rate";
               end if;
               Decode_CAN (Digitize (Samples, First, Last - 1, Ch), Ch,
                           Per_Bit, Items, Max_Items);
            end;
         elsif Protocol = "ws2812" then
            declare
               Ch : constant Channel_Index := Channel_Field (Request, "ch");
               Order : constant String :=
                 (if Has_Field (Request, "order")
                  then String_Field (Request, "order") else "grb");
               Per_Us : constant Long_Float :=
                 Long_Float (Rate) / 1.0E6;
            begin
               if Order /= "grb" and then Order /= "rgb" then
                  raise Request_Error with "order must be grb or rgb";
               end if;
               if Per_Us < 4.0 then
                  raise Request_Error with
                    "WS2812 needs a sample rate of 4 MHz or more";
               end if;
               Decode_WS2812 (Digitize (Samples, First, Last - 1, Ch), Ch,
                              Per_Us, Order = "rgb", Items, Max_Items);
            end;
         else
            raise Request_Error with
              "protocol must be uart, i2c, spi, i2s, onewire, can or ws2812";
         end if;
   end Decode;

end Server.Decode_Request;
