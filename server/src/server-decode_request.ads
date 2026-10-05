-- ***************************************************************************
--                      LogicBridge Server - Decode Requests Specification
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

--  A "decode" request carried out on samples: the protocol and its
--  settings from the request's members (see docs/PROTOCOL.md), for the
--  decode request itself and for a capture that triggers on decoded data

with GNATCOLL.JSON;  use GNATCOLL.JSON;
with Interfaces;     use Interfaces;
with Kingst;
with Server.Decode;

package Server.Decode_Request is

   --  Samples First .. Last - 1, sampled at Rate, decoded as Request
   --  asks, appended to Items; Timeout_Used is the SPI decoder's timeout,
   --  or -1.  Server.Wire.Request_Error for a request that is wrong.
   procedure Decode
     (Request      : JSON_Value;
      Samples      : Kingst.Sample_Array;
      First, Last  : Natural;
      Rate         : Unsigned_64;
      Items        : in out Server.Decode.Item_Vectors.Vector;
      Max_Items    : Positive;
      Timeout_Used : out Integer);

end Server.Decode_Request;
