-- ***************************************************************************
--                      LogicBridge GUI - Channel Decoders Specification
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

--  Decoders belong to channels: the channel carrying the data (UART RX,
--  I2C SDA, SPI MOSI or MISO, I2S data).  A right click on a channel's
--  label shows its menu: its trigger condition, its name, and "Decode
--  as" a protocol, which asks for the protocol's settings (and the other
--  channels it needs) in a dialog.  The label then shows the protocol,
--  the decoded items are drawn over the channel, and every decoder runs
--  again on each new capture.

with GNATCOLL.JSON;
with Interfaces;
with Glib;        use Glib;
with Gtk.Widget;
with Gtk.Window;

package Decoders is

   --  The window the dialogs belong to
   procedure Set_Parent (Window : Gtk.Window.Gtk_Window);

   --  Show the menu of channel Ch's label (Wave_View.On_Label_Menu)
   procedure Show_Menu (Ch : Natural; Button : Guint; Time : Guint32);

   --  Decode the (new) capture with every decoder
   procedure Run_All;

   procedure Remove_All;

   --  The decoders' requests, for a setup file, and taking them back
   function Setup return GNATCOLL.JSON.JSON_Array;
   procedure Load (Requests : GNATCOLL.JSON.JSON_Array);

   --  A trigger on decoded data, set in a decoded channel's menu: the
   --  "match" member of a capture request ({"decoder": .., "values": ..}),
   --  or JSON_Null if there is none.  Its setup member ({"ch", "text",
   --  "hex"}), and taking that back (JSON_Null for none).
   function Match_Request return GNATCOLL.JSON.JSON_Value;
   function Match_Setup return GNATCOLL.JSON.JSON_Value;
   procedure Load_Match (Setup : GNATCOLL.JSON.JSON_Value);

   --  The channels the decoders use: always captured
   function Used_Channels return Interfaces.Unsigned_16;

   --  How values are shown: "hex", "ascii" or "dec"
   procedure Set_Format (Format : String);

   --  The table of what the decoders found, with a field to search it:
   --  choosing a row shows its item.  Hidden while there is nothing.
   function Create_List return Gtk.Widget.Gtk_Widget;

   --  After the window is shown: hides the table until there are items
   procedure After_Show;

   --  The items the table shows (all of them, or those the search
   --  finds), as a CSV file
   procedure Save_CSV (File_Name : String);

   --  The channels' labels changed (a name): show them anew
   procedure Labels_Changed;

   --  Told what the decoders found, for the status line
   type Report_Handler is access procedure (Text : String);
   procedure On_Report (Handler : Report_Handler);

end Decoders;
