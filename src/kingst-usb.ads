-- ***************************************************************************
--                      Kingst - libusb-1.0 Binding Specification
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

--  A thin binding to the parts of libusb-1.0 the analyzer needs:
--  finding devices, opening them, control and bulk transfers.  Errors
--  raise USB_Error with libusb's name for the error.

private with System;

package Kingst.USB is

   --  Links against the runtime library; the -dev package (and its
   --  libusb-1.0.so symlink) is not needed.
   pragma Linker_Options ("-l:libusb-1.0.so.0");

   USB_Error : exception;

   --  The standard USB device descriptor, laid out as in C
   type Device_Descriptor is record
      Length             : Unsigned_8;
      Descriptor_Type    : Unsigned_8;
      BCD_USB            : Unsigned_16;
      Device_Class       : Unsigned_8;
      Device_Sub_Class   : Unsigned_8;
      Device_Protocol    : Unsigned_8;
      Max_Packet_Size_0  : Unsigned_8;
      Vendor_ID          : Unsigned_16;
      Product_ID         : Unsigned_16;
      BCD_Device         : Unsigned_16;
      Manufacturer_Index : Unsigned_8;
      Product_Index      : Unsigned_8;
      Serial_Index       : Unsigned_8;
      Num_Configurations : Unsigned_8;
   end record
     with Convention => C;

   type Device_Info is record
      Bus, Address : Unsigned_8;
      Descriptor   : Device_Descriptor;
   end record;

   type Device_Info_Array is array (Positive range <>) of Device_Info;

   --  Initialise libusb's default context; safe to call more than once
   procedure Initialize;

   --  All devices on the system with this vendor ID
   function Find (Vendor_ID : Unsigned_16) return Device_Info_Array;

   type Handle is private;
   Null_Handle : constant Handle;

   function Open (Bus, Address : Unsigned_8) return Handle;
   procedure Close (H : in out Handle);

   procedure Set_Configuration (H : Handle; Configuration : Integer);
   procedure Claim_Interface (H : Handle; Number : Integer);
   procedure Release_Interface (H : Handle; Number : Integer);

   --  Vendor-class control requests, device-to-host and host-to-device
   procedure Control_Out
     (H          : Handle;
      Request    : Unsigned_8;
      Value      : Unsigned_16;
      Index      : Unsigned_16;
      Data       : Byte_Array;
      Timeout_Ms : Natural := 200);

   procedure Control_In
     (H          : Handle;
      Request    : Unsigned_8;
      Value      : Unsigned_16;
      Index      : Unsigned_16;
      Data       : out Byte_Array;
      Timeout_Ms : Natural := 200);

   procedure Bulk_Out
     (H          : Handle;
      Endpoint   : Unsigned_8;
      Data       : Byte_Array;
      Timeout_Ms : Natural := 200);

   --  Read up to Data'Length bytes.  A timeout is not an error: Received
   --  says how much arrived before it.
   procedure Bulk_In
     (H          : Handle;
      Endpoint   : Unsigned_8;
      Data       : out Byte_Array;
      Received   : out Natural;
      Timeout_Ms : Natural := 500);

   function Error_Name (Code : Integer) return String;

private

   type Handle is new System.Address;
   Null_Handle : constant Handle := Handle (System.Null_Address);

end Kingst.USB;
