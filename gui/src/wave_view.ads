-- ***************************************************************************
--                      LogicBridge GUI - Waveform View Specification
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

--  The logic display: a row per channel under a time ruler and an
--  overview of the whole capture, drawn with Cairo from the server's
--  "view" replies, so captures of any length stay quick.
--
--  Rows: the channels that are on, captured or decoded (or all 16).
--  On a label at the left, a click turns the channel on or off for the
--  next capture, and a right click opens its menu (Main_Window's: its
--  trigger, decoder and name).
--
--  On the waveforms:
--    wheel              zoom around the pointer
--    drag               pan
--    right drag         zoom to the range dragged over
--    right click        show everything
--    click              place cursor A (shift-click: B) on the edge next
--                       to the pointer, if one is near; drag a cursor to
--                       move it
--    pointing           the pulse under the pointer: its width, period
--                       and frequency
--  In the overview at the top, a click or drag moves the view.
--
--  Keys (with the pointer in the display):
--    Left, Right        pan              + -, Up, Down   zoom
--    F                  show everything  T               to the trigger
--    Home, End          to the start, the end
--    N, P               cursor A to the next, previous edge of the
--                       channel under the pointer
--    Escape             remove the cursors
--    Space              run a capture (On_Run)

with Gtk.Drawing_Area;
with GNATCOLL.JSON;  use GNATCOLL.JSON;
with Glib;           use Glib;
with Interfaces;     use Interfaces;

package Wave_View is

   function Create return Gtk.Drawing_Area.Gtk_Drawing_Area;

   --  The capture members of a "capture" event or reply, or the hello's
   --  "capture" (null for none).  Shows all of a new capture; or, with
   --  Keep_View and a capture as long and as fast as the one before, the
   --  part of it that was in view (counted from the trigger, if both
   --  have one): what was looked at stays in view, run after run.
   procedure Set_Capture (Info : JSON_Value; Keep_View : Boolean := False);

   --  Channels to capture next, as set on the labels
   function Enabled return Unsigned_16;
   procedure Set_Enabled (Mask : Unsigned_16);

   --  Rows for all 16 channels, or only for those in use
   procedure Show_All_Channels (On : Boolean);

   --  The trigger set on the labels, as the protocol's text ("0r,3h")
   function Trigger return String;
   procedure Set_Trigger (Text : String);

   --  One channel's trigger condition: ' ' none, 'r' rising, 'f'
   --  falling, 'h' high, 'l' low.  Setting an edge clears an edge on any
   --  other channel, since only one is allowed.
   function Channel_Trigger (Ch : Natural) return Character;
   procedure Set_Channel_Trigger (Ch : Natural; Condition : Character);

   --  The stop condition, the same way: the server cuts the capture where
   --  it is met after the trigger.  Stop_Sample is where that was in the
   --  capture shown, -1 if nowhere.
   function Stop_On return String;
   procedure Set_Stop_On (Text : String);
   function Channel_Stop (Ch : Natural) return Character;
   procedure Set_Channel_Stop (Ch : Natural; Condition : Character);
   function Stop_Sample return Integer;

   --  A trigger on decoded data on channel Ch: what it waits for, shown
   --  on the label ("" for none)
   procedure Set_Match (Ch : Natural; Text : String);

   --  Something set elsewhere changed what a setup holds
   procedure Changed_Setup;

   --  The segments of the capture shown, if it is a gated one (0 if not);
   --  PageDown and PageUp show the next and the one before
   function Segment_Count return Natural;

   --  Segment K (1 .. Segment_Count): its samples First .. Last - 1,
   --  where its start and stop conditions were (Stop -1 if it was cut
   --  off), the time of its start (as the ruler shows it), its length
   --  from start to stop (-1.0 if cut off), and the time from the segment
   --  before's stop to its start (-1.0 for the first)
   type Segment_Info is record
      First, Last : Natural := 0;
      Start       : Natural := 0;
      Stop        : Integer := -1;
      Time        : Long_Float := 0.0;
      Length      : Long_Float := -1.0;
      Gap         : Long_Float := -1.0;
   end record;
   function Segment (K : Positive) return Segment_Info;

   --  Show the whole of segment K
   procedure Show_Segment (K : Positive);

   --  A channel's own name ("" for none), and what its label shows: the
   --  name, or D0 .. D15
   function Channel_Name (Ch : Natural) return String;
   procedure Set_Channel_Name (Ch : Natural; Name : String);
   function Channel_Label (Ch : Natural) return String;

   --  A short text on a channel's label, such as its decoder: "UART"
   procedure Set_Tag (Ch : Natural; Text : String);

   --  Called for a right click on a channel's label, to show its menu
   type Label_Menu_Handler is access procedure
     (Ch : Natural; Button : Guint; Time : Guint32);
   procedure On_Label_Menu (Handler : Label_Menu_Handler);

   --  Shown in the top right corner, e.g. "waiting for trigger"
   procedure Set_Status (Text : String);

   --  Items of a "decode" reply, drawn over their channels.  Format is
   --  "hex", "ascii" or "dec".
   procedure Set_Decoded (Items : JSON_Array; Format : String);
   procedure Clear_Decoded;

   --  Show samples First .. Last - 1 (and a little around them), with
   --  cursor A at First
   procedure Zoom_To (First, Last : Natural);

   --  Show exactly samples First .. Last - 1 (kept within the capture)
   procedure Show_Range (First, Last : Integer);

   --  Where the capture's trigger is, -1 if it has none
   function Trigger_Sample return Integer;

   --  The samples in view, First .. Last - 1
   procedure View_Range (First, Last : out Natural);

   --  The time of a sample as the ruler shows it: from the trigger, or
   --  from the start; seconds
   function Time_Of (Sample : Natural) return Long_Float;

   --  A time with the capture's resolution: "20.5123 ms"
   function Time_Text (Seconds : Long_Float) return String;

   --  Called when the view's range, the channels or the cursors change
   type Change_Handler is access procedure;
   procedure On_Change (Handler : Change_Handler);

   --  Called when Space is pressed in the display
   procedure On_Run (Handler : Change_Handler);

   --  Called when the segments change: a new capture, or its segments come
   procedure On_Segments_Changed (Handler : Change_Handler);


   --  The display as it is, as a PNG file
   procedure Save_PNG (File_Name : String);

end Wave_View;
