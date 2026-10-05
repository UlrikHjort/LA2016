-- ***************************************************************************
--                      Kingst - libusb-1.0 Binding Body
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

with Interfaces.C;          use Interfaces.C;
with Interfaces.C.Strings;

package body Kingst.USB is


   Vendor_Out : constant Unsigned_8 := 16#40#;
   Vendor_In  : constant Unsigned_8 := 16#C0#;
   Endpoint_In : constant Unsigned_8 := 16#80#;

   Error_Timeout : constant := -7;

   type Device_Array is array (0 .. 4095) of System.Address
     with Convention => C;
   type Device_Array_Ptr is access all Device_Array
     with Convention => C;

   function C_Init (Ctx : System.Address) return int;
   pragma Import (C, C_Init, "libusb_init");

   function C_Get_Device_List
     (Ctx  : System.Address;
      List : access Device_Array_Ptr) return long;
   pragma Import (C, C_Get_Device_List, "libusb_get_device_list");

   procedure C_Free_Device_List (List : Device_Array_Ptr; Unref : int);
   pragma Import (C, C_Free_Device_List, "libusb_free_device_list");

   function C_Get_Device_Descriptor
     (Dev  : System.Address;
      Desc : access Device_Descriptor) return int;
   pragma Import (C, C_Get_Device_Descriptor,
                  "libusb_get_device_descriptor");

   function C_Get_Bus_Number (Dev : System.Address) return unsigned_char;
   pragma Import (C, C_Get_Bus_Number, "libusb_get_bus_number");

   function C_Get_Device_Address (Dev : System.Address) return unsigned_char;
   pragma Import (C, C_Get_Device_Address, "libusb_get_device_address");

   function C_Open
     (Dev : System.Address;
      H   : access System.Address) return int;
   pragma Import (C, C_Open, "libusb_open");

   procedure C_Close (H : System.Address);
   pragma Import (C, C_Close, "libusb_close");

   function C_Set_Configuration (H : System.Address; Config : int) return int;
   pragma Import (C, C_Set_Configuration, "libusb_set_configuration");

   function C_Claim_Interface (H : System.Address; N : int) return int;
   pragma Import (C, C_Claim_Interface, "libusb_claim_interface");

   function C_Release_Interface (H : System.Address; N : int) return int;
   pragma Import (C, C_Release_Interface, "libusb_release_interface");

   function C_Control_Transfer
     (H            : System.Address;
      Request_Type : unsigned_char;
      Request      : unsigned_char;
      Value        : unsigned_short;
      Index        : unsigned_short;
      Data         : System.Address;
      Length       : unsigned_short;
      Timeout      : unsigned) return int;
   pragma Import (C, C_Control_Transfer, "libusb_control_transfer");

   function C_Bulk_Transfer
     (H           : System.Address;
      Endpoint    : unsigned_char;
      Data        : System.Address;
      Length      : int;
      Transferred : access int;
      Timeout     : unsigned) return int;
   pragma Import (C, C_Bulk_Transfer, "libusb_bulk_transfer");

   function C_Error_Name (Code : int) return Strings.chars_ptr;
   pragma Import (C, C_Error_Name, "libusb_error_name");

   Initialized : Boolean := False;

   function Error_Name (Code : Integer) return String is
     (Strings.Value (C_Error_Name (int (Code))));

   procedure Check (Code : int; What : String) is
   begin
      if Code < 0 then
         raise USB_Error with What & ": " & Error_Name (Integer (Code));
      end if;
   end Check;

   function Address_Of (Data : Byte_Array) return System.Address is
     (if Data'Length = 0 then System.Null_Address
      else Data (Data'First)'Address);

   procedure Initialize is
   begin
      if not Initialized then
         Check (C_Init (System.Null_Address), "libusb_init");
         Initialized := True;
      end if;
   end Initialize;

   function Find (Vendor_ID : Unsigned_16) return Device_Info_Array is
      List   : aliased Device_Array_Ptr;
      Count  : long;
      Result : Device_Info_Array (1 .. 32);
      Last   : Natural := 0;
   begin
      Initialize;
      Count := C_Get_Device_List (System.Null_Address, List'Access);
      Check (int (Count), "libusb_get_device_list");
      for I in 0 .. Integer (Count) - 1 loop
         declare
            Desc : aliased Device_Descriptor;
         begin
            if C_Get_Device_Descriptor (List (I), Desc'Access) = 0
              and then Desc.Vendor_ID = Vendor_ID
              and then Last < Result'Last
            then
               Last := Last + 1;
               Result (Last) :=
                 (Bus        => Unsigned_8 (C_Get_Bus_Number (List (I))),
                  Address    => Unsigned_8 (C_Get_Device_Address (List (I))),
                  Descriptor => Desc);
            end if;
         end;
      end loop;
      C_Free_Device_List (List, 1);
      return Result (1 .. Last);
   end Find;

   function Open (Bus, Address : Unsigned_8) return Handle is
      List  : aliased Device_Array_Ptr;
      Count : long;
      H     : aliased System.Address := System.Null_Address;
      Code  : int := 0;
      Found : Boolean := False;
   begin
      Initialize;
      Count := C_Get_Device_List (System.Null_Address, List'Access);
      Check (int (Count), "libusb_get_device_list");
      for I in 0 .. Integer (Count) - 1 loop
         if Unsigned_8 (C_Get_Bus_Number (List (I))) = Bus
           and then Unsigned_8 (C_Get_Device_Address (List (I))) = Address
         then
            Found := True;
            Code := C_Open (List (I), H'Access);
            exit;
         end if;
      end loop;
      --  The open handle holds its own reference to the device
      C_Free_Device_List (List, 1);
      if not Found then
         raise USB_Error with "no USB device at that bus and address";
      end if;
      Check (Code, "libusb_open");
      return Handle (H);
   end Open;

   procedure Close (H : in out Handle) is
   begin
      if H /= Null_Handle then
         C_Close (System.Address (H));
         H := Null_Handle;
      end if;
   end Close;

   procedure Set_Configuration (H : Handle; Configuration : Integer) is
   begin
      Check (C_Set_Configuration (System.Address (H), int (Configuration)),
             "libusb_set_configuration");
   end Set_Configuration;

   procedure Claim_Interface (H : Handle; Number : Integer) is
   begin
      Check (C_Claim_Interface (System.Address (H), int (Number)),
             "libusb_claim_interface");
   end Claim_Interface;

   procedure Release_Interface (H : Handle; Number : Integer) is
      Ignored : constant int :=
        C_Release_Interface (System.Address (H), int (Number));
   begin
      null;
   end Release_Interface;

   procedure Control
     (H          : Handle;
      Direction  : Unsigned_8;
      Request    : Unsigned_8;
      Value      : Unsigned_16;
      Index      : Unsigned_16;
      Buffer     : System.Address;
      Length     : Natural;
      Timeout_Ms : Natural)
   is
      Code : constant int :=
        C_Control_Transfer
          (System.Address (H), unsigned_char (Direction),
           unsigned_char (Request), unsigned_short (Value),
           unsigned_short (Index), Buffer, unsigned_short (Length),
           unsigned (Timeout_Ms));
   begin
      Check (Code, "control request" & Unsigned_8'Image (Request));
      if Integer (Code) /= Length then
         raise USB_Error with "control request" & Unsigned_8'Image (Request)
           & ": short transfer," & int'Image (Code) & " of"
           & Natural'Image (Length) & " bytes";
      end if;
   end Control;

   procedure Control_Out
     (H          : Handle;
      Request    : Unsigned_8;
      Value      : Unsigned_16;
      Index      : Unsigned_16;
      Data       : Byte_Array;
      Timeout_Ms : Natural := 200) is
   begin
      Control (H, Vendor_Out, Request, Value, Index, Address_Of (Data),
               Data'Length, Timeout_Ms);
   end Control_Out;

   --  libusb fills Data through its address, which the compiler cannot
   --  see
   pragma Warnings (Off, "formal parameter ""Data"" is read but never assigned");

   procedure Control_In
     (H          : Handle;
      Request    : Unsigned_8;
      Value      : Unsigned_16;
      Index      : Unsigned_16;
      Data       : out Byte_Array;
      Timeout_Ms : Natural := 200) is
   begin
      Control (H, Vendor_In, Request, Value, Index, Address_Of (Data),
               Data'Length, Timeout_Ms);
   end Control_In;

   procedure Bulk_Out
     (H          : Handle;
      Endpoint   : Unsigned_8;
      Data       : Byte_Array;
      Timeout_Ms : Natural := 200)
   is
      Done : aliased int := 0;
      Code : constant int :=
        C_Bulk_Transfer (System.Address (H), unsigned_char (Endpoint),
                         Address_Of (Data), int (Data'Length), Done'Access,
                         unsigned (Timeout_Ms));
   begin
      Check (Code, "bulk write");
      if Integer (Done) /= Data'Length then
         raise USB_Error with "bulk write: short transfer";
      end if;
   end Bulk_Out;

   procedure Bulk_In
     (H          : Handle;
      Endpoint   : Unsigned_8;
      Data       : out Byte_Array;
      Received   : out Natural;
      Timeout_Ms : Natural := 500)
   is
      Done : aliased int := 0;
      Code : constant int :=
        C_Bulk_Transfer (System.Address (H),
                         unsigned_char (Endpoint or Endpoint_In),
                         Address_Of (Data), int (Data'Length), Done'Access,
                         unsigned (Timeout_Ms));
   begin
      if Code /= 0 and then Code /= Error_Timeout then
         Check (Code, "bulk read");
      end if;
      Received := Natural (Done);
   end Bulk_In;

end Kingst.USB;
