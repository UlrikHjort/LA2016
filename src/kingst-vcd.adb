-- ***************************************************************************
--                      Kingst - VCD Writer Body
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

with Ada.Strings.Fixed;
with Ada.Text_IO;  use Ada.Text_IO;

package body Kingst.VCD is

   function Image (N : Unsigned_64) return String is
     (Ada.Strings.Fixed.Trim (Unsigned_64'Image (N), Ada.Strings.Left));

   --  VCD identifiers are printable characters; one per channel
   function Id (Ch : Channel_Index) return Character is
     (Character'Val (Character'Pos ('!') + Ch));

   procedure Write
     (File_Name : String;
      Samples   : Sample_Array;
      Rate_Hz   : Unsigned_64;
      Channels  : Channel_Mask;
      Names     : Name_List := No_Names;
      Position  : access function (Index : Natural) return Long_Long_Integer
        := null)
   is
      --  A VCD name is one word
      function Name (Ch : Channel_Index) return String is
         S : String := To_String (Names (Ch));
      begin
         if S = "" then
            return "D" & Ada.Strings.Fixed.Trim (Ch'Image, Ada.Strings.Left);
         end if;
         for C of S loop
            if C <= ' ' or else C = '$' then
               C := '_';
            end if;
         end loop;
         return S;
      end Name;

      File : File_Type;
      --  A timescale of 1 ns fits every rate up to 1 GHz in whole steps
      --  when the rate divides 1e9; otherwise times are rounded.
      Rate : constant Unsigned_64 := Unsigned_64'Max (1, Rate_Hz);

      function Time_Of (Index : Natural) return Unsigned_64 is
        (if Position = null
         then Unsigned_64 (Index) * 1_000_000_000 / Rate
         else Unsigned_64 (Long_Float (Position (Index)) * 1.0E9
                           / Long_Float (Rate)));

      procedure Put_Changes (Old, Now : Sample; All_Of_Them : Boolean) is
      begin
         for Ch in Channel_Index loop
            declare
               Bit : constant Sample := Shift_Left (1, Ch);
            begin
               if (Channels and Bit) /= 0
                 and then (All_Of_Them or else ((Old xor Now) and Bit) /= 0)
               then
                  Put_Line (File, (if (Now and Bit) /= 0 then "1" else "0")
                            & Id (Ch));
               end if;
            end;
         end loop;
      end Put_Changes;
   begin
      Create (File, Out_File, File_Name);
      Put_Line (File, "$version Kingst LA Ada tools $end");
      Put_Line (File, "$comment samplerate " & Image (Rate) & " Hz $end");
      Put_Line (File, "$timescale 1 ns $end");
      Put_Line (File, "$scope module logic $end");
      for Ch in Channel_Index loop
         if (Channels and Shift_Left (1, Ch)) /= 0 then
            Put_Line (File, "$var wire 1 " & Id (Ch) & " " & Name (Ch)
                      & " $end");
         end if;
      end loop;
      Put_Line (File, "$upscope $end");
      Put_Line (File, "$enddefinitions $end");

      if Samples'Length > 0 then
         Put_Line (File, "#0");
         Put_Line (File, "$dumpvars");
         Put_Changes (0, Samples (Samples'First), True);
         Put_Line (File, "$end");
         for I in Samples'First + 1 .. Samples'Last loop
            if ((Samples (I) xor Samples (I - 1)) and Channels) /= 0 then
               Put_Line (File, "#" & Image (Time_Of (I - Samples'First)));
               Put_Changes (Samples (I - 1), Samples (I), False);
            end if;
         end loop;
         Put_Line (File, "#" & Image (Time_Of (Samples'Length - 1) + 1_000_000_000 / Rate));
      end if;
      Close (File);
   end Write;

end Kingst.VCD;
