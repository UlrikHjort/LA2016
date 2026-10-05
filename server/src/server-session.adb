-- ***************************************************************************
--                      LogicBridge Server - Session Body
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

with Ada.Calendar;
with Ada.Containers.Doubly_Linked_Lists;
with Ada.Containers.Ordered_Maps;
with Ada.Containers.Vectors;
with Ada.Exceptions;           use Ada.Exceptions;
with Ada.Strings.Unbounded;    use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada.Unchecked_Deallocation;
with Interfaces;               use Interfaces;

with GNATCOLL.JSON;            use GNATCOLL.JSON;

with Kingst;                   use Kingst;
with Kingst.Device;            use Kingst.Device;
with Kingst.Simulator;
with Kingst.USB;

with Server.Captures;
with Server.Decode;
with Server.Decode_Request;
with Server.Web;
with Server.Wire;              use Server.Wire;

package body Server.Session is

   use GNAT.Sockets;

   --  Larger captures would need gigabytes of memory here
   Max_Capture_Samples : constant := 200_000_000;

   -- -------------------------------------------------------------------------
   --  The analyzer, owned by the worker task once Run has started
   -- -------------------------------------------------------------------------

   Source       : Source_Kind := Simulated;
   Analyzer     : Kingst.Device.Analyzer;
   Source_Model : Model_Info := Models (Find_Model (16#0B#, 16#10#));
   Source_Made  : Unbounded_String := To_Unbounded_String ("simulated");

   --  For opening the analyzer again after it was unplugged
   Firmware_Path : Unbounded_String;
   Lost          : Boolean := False;   --  the worker's: a USB error came

   procedure Open_Source
     (Kind         : Source_Kind;
      Firmware_Dir : String := "") is
   begin
      Source := Kind;
      Firmware_Path := To_Unbounded_String (Firmware_Dir);
      if Kind = Hardware then
         Analyzer.Open (Firmware_Dir);
         Source_Model := Analyzer.Model;
         Source_Made  := To_Unbounded_String (Analyzer.Manufacture_Date);
      end if;
   end Open_Source;

   -- -------------------------------------------------------------------------
   --  Clients
   --
   --  Each client has a reader task, which passes its request lines to the
   --  session loop through Inputs, and a writer task, which sends what the
   --  loop puts in its Outbox.  Only the session loop keeps the table of
   --  clients and the capture.
   -- -------------------------------------------------------------------------

   type Client_Id is new Positive;

   --  Events a client may have waiting before further ones are dropped,
   --  so a slow client cannot hold up the others; replies are never
   --  dropped
   Max_Queued_Events : constant := 32;

   type Outgoing is record
      Data     : Unbounded_String;   --  message line and payload, encoded
      Is_Event : Boolean;
   end record;

   package Outgoing_Lists is new Ada.Containers.Doubly_Linked_Lists (Outgoing);

   protected type Outbox is
      procedure Put (Data : String; Is_Event : Boolean);
      procedure Close;
      --  The next message; Closed once the box is closed and empty
      entry Get (Data : out Unbounded_String; Closed : out Boolean);
   private
      Items     : Outgoing_Lists.List;
      Events    : Natural := 0;
      Is_Closed : Boolean := False;
   end Outbox;

   protected body Outbox is
      procedure Put (Data : String; Is_Event : Boolean) is
      begin
         if Is_Closed or else (Is_Event and then Events >= Max_Queued_Events)
         then
            return;
         end if;
         Items.Append ((To_Unbounded_String (Data), Is_Event));
         if Is_Event then
            Events := Events + 1;
         end if;
      end Put;

      procedure Close is
      begin
         Is_Closed := True;
      end Close;

      entry Get (Data : out Unbounded_String; Closed : out Boolean)
        when not Items.Is_Empty or else Is_Closed
      is
      begin
         Closed := Items.Is_Empty;
         if not Closed then
            Data := Items.First_Element.Data;
            if Items.First_Element.Is_Event then
               Events := Events - 1;
            end if;
            Items.Delete_First;
         end if;
      end Get;
   end Outbox;

   type Outbox_Access is access Outbox;

   -- -------------------------------------------------------------------------
   --  Work for the analyzer
   -- -------------------------------------------------------------------------

   type Job_Kind is (Capture_Job, PWM_Job, Pins_Job);

   Max_Match_Values : constant := 64;
   type Value_List is array (1 .. Max_Match_Values) of Unsigned_32;

   type Job is record
      Kind      : Job_Kind := Pins_Job;
      Client    : Client_Id := 1;
      Request   : Unbounded_String;          --  the request's "id", as JSON
      Rate      : Unsigned_64 := 1_000_000;
      Samples   : Natural := 0;
      Channels  : Channel_Mask := 0;
      Threshold : Float := 1.6;
      Trigger   : Trigger_Spec := No_Trigger;
      Stop_On   : Trigger_Spec := No_Trigger;   --  found by us, afterwards
      Pre       : Natural := 10;
      Timeout   : Duration := 86_400.0;
      Streaming : Boolean := False;
      --  Gated: every stretch from the trigger to Stop_On, from a stream
      Gate      : Boolean := False;
      Margin    : Natural := 32;          --  samples kept before and after each
      Run_For   : Duration := 0.0;        --  0: until full or stopped
      Max_Segments : Natural := 0;        --  0: no limit
      --  Triggered on decoded data: the decoder (a "decode" request, as
      --  JSON text) and the values to find, one after the other
      Match     : Boolean := False;
      Match_Decoder : Unbounded_String;
      Match_Values  : Value_List := (others => 0);
      Match_Count   : Natural := 0;
      PWM_Ch    : PWM_Channel := 1;
      PWM_On    : Boolean := False;
      Frequency : Float := 1_000.0;
      Duty      : Float := 50.0;
   end record;

   protected Jobs is
      --  Only when not Busy
      procedure Put (J : Job);
      entry Get (J : out Job);
      procedure Finished;
      function Busy return Boolean;
      function Running return Job_Kind;
      procedure Request_Stop;
      function Stop_Requested return Boolean;
   private
      Pending   : Boolean := False;
      Next      : Job;
      Is_Busy   : Boolean := False;
      Kind      : Job_Kind := Pins_Job;
      Stopping  : Boolean := False;
   end Jobs;

   protected body Jobs is
      procedure Put (J : Job) is
      begin
         Next := J;
         Pending := True;
         Is_Busy := True;
         Kind := J.Kind;
         Stopping := False;
      end Put;

      entry Get (J : out Job) when Pending is
      begin
         J := Next;
         Pending := False;
      end Get;

      procedure Finished is
      begin
         Is_Busy := False;
      end Finished;

      function Busy return Boolean is (Is_Busy);
      function Running return Job_Kind is (Kind);

      procedure Request_Stop is
      begin
         Stopping := True;
      end Request_Stop;

      function Stop_Requested return Boolean is (Stopping);
   end Jobs;

   function Stop_Requested return Boolean is (Jobs.Stop_Requested);

   --  A stream with a stop condition is watched as it arrives, and ended
   --  where the condition is met
   Watched     : Sample_Array_Access;
   Watch_For   : Trigger_Spec := No_Trigger;
   Watched_To  : Natural := 0;     --  searched up to here
   Watch_Found : Integer := -1;

   procedure Watch_Stream (Captured : Natural) is
   begin
      if Watch_Found < 0 and then Captured >= 2
        and then Captured - 1 > Watched_To
      then
         Watch_Found := Find (Watch_For, Watched.all, Watched_To,
                              Captured - 1);
         Watched_To := Captured - 1;
      end if;
   end Watch_Stream;

   function Stream_Done return Boolean is
     (Jobs.Stop_Requested or else Watch_Found >= 0);


   -- -------------------------------------------------------------------------
   --  What reaches the session loop
   -- -------------------------------------------------------------------------

   type Input_Kind is (Connected, Line, Disconnected, Job_Done, Progress);

   type Input is record
      Kind     : Input_Kind;
      Client   : Client_Id;
      Text     : Unbounded_String;   --  request line, peer address, error
      Sock     : Socket_Type := No_Socket;   --  for Connected
      Web      : Boolean := False;   --  for Connected: a WebSocket client
      --  For Job_Done
      Done     : Job;
      Ok       : Boolean := True;
      Samples  : Sample_Array_Access;
      Count    : Natural := 0;
      Trigger  : Integer := -1;
      Stop     : Integer := -1;      --  where the stop condition was met
      Pins     : Channel_Mask := 0;
      --  A gated capture's segments; for Progress, also Count kept so far
      Segs     : Server.Captures.Segment_Vectors.Vector;
      Seg_Count : Natural := 0;
      Streamed : Long_Long_Integer := 0;    --  samples of the stream
   end record;

   package Input_Lists is new Ada.Containers.Doubly_Linked_Lists (Input);

   protected Inputs is
      procedure Put (Item : Input);
      entry Get (Item : out Input);
   private
      Items : Input_Lists.List;
   end Inputs;

   protected body Inputs is
      procedure Put (Item : Input) is
      begin
         Items.Append (Item);
      end Put;

      entry Get (Item : out Input) when not Items.Is_Empty is
      begin
         Item := Items.First_Element;
         Items.Delete_First;
      end Get;
   end Inputs;

   --  Most of a large array unused: keep only what is used
   procedure Shrink (Result : in out Input) is
   begin
      if Result.Count < Result.Samples'Length / 2 then
         declare
            Kept : constant Sample_Array_Access :=
              new Sample_Array'(Result.Samples (0 .. Result.Count - 1));
         begin
            Free (Result.Samples);
            Result.Samples := Kept;
         end;
      end if;
   end Shrink;

   -- -------------------------------------------------------------------------
   --  A gated capture: the samples stream through Gate_Feed, which keeps
   --  each stretch from the start condition to the stop condition, with
   --  Margin samples before and after, one after the other in Gate_Out
   -- -------------------------------------------------------------------------

   use Server.Captures;

   Max_Margin : constant := 1_048_576;

   type Gate_State is (Waiting, Inside, Trailing);

   Gate_Start, Gate_Stop : Matcher;
   Gate_Out      : Sample_Array_Access;
   Gate_Filled   : Natural := 0;
   Gate_Full     : Boolean := False;
   Gate_Margin   : Natural := 0;
   Gate_Ring     : Sample_Array (0 .. Max_Margin - 1);   --  the last samples
   Gate_Ring_N   : Natural := 0;
   Gate_Ring_At  : Natural := 0;                         --  next one goes here
   Gate          : Gate_State := Waiting;
   Gate_Trail    : Natural := 0;
   Gate_Prev     : Sample := 0;
   Gate_Has_Prev : Boolean := False;
   Gate_Pos      : Long_Long_Integer := 0;     --  the next sample's place
   Gate_Segs     : Segment_Vectors.Vector;
   Gate_Current  : Segment;
   Gate_Job      : Job;
   Gate_Began    : Ada.Calendar.Time;
   Gate_Report   : Ada.Calendar.Time;

   procedure Gate_Begin (J : Job; Into : Sample_Array_Access) is
   begin
      Gate_Job := J;
      Gate_Start := To_Matcher (J.Trigger);
      Gate_Stop := To_Matcher (J.Stop_On);
      Gate_Out := Into;
      Gate_Filled := 0;
      Gate_Full := False;
      Gate_Margin := Natural'Min (Max_Margin, J.Margin);
      Gate_Ring_N := 0;
      Gate_Ring_At := 0;
      Gate := Waiting;
      Gate_Has_Prev := False;
      Gate_Pos := 0;
      Gate_Segs.Clear;
      Gate_Began := Ada.Calendar.Clock;
      Gate_Report := Gate_Began;
   end Gate_Begin;

   procedure Gate_Close is
   begin
      Gate_Current.Last := Gate_Filled;
      if Gate_Current.Last > Gate_Current.First then
         Gate_Segs.Append (Gate_Current);
      end if;
      Gate := Waiting;
      Gate_Ring_N := 0;
   end Gate_Close;

   procedure Gate_Feed (Samples : Sample_Array) is
      procedure Keep (X : Sample) is
      begin
         if Gate_Filled >= Gate_Out'Length then
            Gate_Full := True;
         else
            Gate_Out (Gate_Filled) := X;
            Gate_Filled := Gate_Filled + 1;
         end if;
      end Keep;
   begin
      for X of Samples loop
         exit when Gate_Full
           or else (Gate_Job.Max_Segments > 0
                    and then Natural (Gate_Segs.Length) >= Gate_Job.Max_Segments);
         case Gate is
            when Waiting =>
               if Gate_Has_Prev and then Matches (Gate_Start, Gate_Prev, X) then
                  Gate_Current :=
                    (First     => Gate_Filled,
                     Last      => Gate_Filled,
                     At_Sample => Gate_Pos - Long_Long_Integer (Gate_Ring_N),
                     Start     => -1,
                     Stop      => -1);
                  for K in 0 .. Gate_Ring_N - 1 loop
                     Keep (Gate_Ring ((Gate_Ring_At + Gate_Margin - Gate_Ring_N + K)
                                      mod Gate_Margin));
                  end loop;
                  Gate_Current.Start := Gate_Filled;
                  Keep (X);
                  Gate := Inside;
               elsif Gate_Margin > 0 then
                  Gate_Ring (Gate_Ring_At) := X;
                  Gate_Ring_At := (Gate_Ring_At + 1) mod Gate_Margin;
                  Gate_Ring_N := Natural'Min (Gate_Margin, Gate_Ring_N + 1);
               end if;
            when Inside =>
               Keep (X);
               if not Gate_Full and then Matches (Gate_Stop, Gate_Prev, X) then
                  Gate_Current.Stop := Gate_Filled - 1;
                  Gate_Trail := Gate_Margin;
                  if Gate_Trail = 0 then
                     Gate_Close;
                  else
                     Gate := Trailing;
                  end if;
               end if;
            when Trailing =>
               Keep (X);
               Gate_Trail := Gate_Trail - 1;
               if Gate_Trail = 0 then
                  Gate_Close;
               end if;
         end case;
         Gate_Prev := X;
         Gate_Has_Prev := True;
         Gate_Pos := Gate_Pos + 1;
      end loop;
   end Gate_Feed;

   --  Asked after each piece: whether the gated capture is done; and
   --  twice a second it tells everyone how far it is
   function Gate_Done return Boolean is
      use type Ada.Calendar.Time;
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   begin
      if Now >= Gate_Report then
         Gate_Report := Now + 0.5;
         Inputs.Put ((Kind => Progress, Client => Gate_Job.Client,
                      Count => Gate_Filled,
                      Seg_Count => Natural (Gate_Segs.Length),
                      Streamed => Gate_Pos, Done => Gate_Job, others => <>));
      end if;
      return Jobs.Stop_Requested
        or else Gate_Full
        or else (Gate_Job.Max_Segments > 0
                 and then Natural (Gate_Segs.Length) >= Gate_Job.Max_Segments)
        or else (Gate_Job.Run_For > 0.0 and then Now - Gate_Began >= Gate_Job.Run_For);
   end Gate_Done;

   procedure Gate_Finish (Result : in out Input) is
   begin
      if Gate /= Waiting then
         Gate_Close;
      end if;
      Result.Count := Gate_Filled;
      Result.Segs := Gate_Segs;
      Result.Streamed := Gate_Pos;
      Result.Trigger :=
        (if Gate_Segs.Is_Empty then -1 else Gate_Segs.First_Element.Start);
   end Gate_Finish;

   procedure Gate_Simulated (J : Job; Result : in out Input) is
      Piece : Sample_Array_Access := new Sample_Array (0 .. 262_143);
      At_Sample : Unsigned_64 := 0;
   begin
      Gate_Begin (J, Result.Samples);
      while not Gate_Done loop
         Kingst.Simulator.Generate (J.Rate, J.Channels, At_Sample, Piece.all);
         Gate_Feed (Piece.all);
         At_Sample := At_Sample + Piece'Length;
      end loop;
      Free (Piece);
      Gate_Finish (Result);
   end Gate_Simulated;

   -- -------------------------------------------------------------------------
   --  Triggered on decoded data: the stream goes into a ring, and every
   --  so often the newest part of it is decoded and searched for the
   --  values; once they are found, the capture is what lies around them
   -- -------------------------------------------------------------------------

   Match_Job     : Job;
   Match_Decoder : JSON_Value;
   Match_Ring    : Sample_Array_Access;
   Match_Window  : Sample_Array_Access;
   Match_Pos     : Long_Long_Integer := 0;   --  samples so far
   Match_Done_To : Long_Long_Integer := 0;   --  decoded up to here
   Match_From    : Long_Long_Integer := 0;   --  no match starts before
   Match_Found   : Long_Long_Integer := -1;  --  where the first value starts
   Match_Step    : Natural := 0;             --  decode this often
   Match_Overlap : Natural := 0;             --  and this much again
   Match_Pre     : Natural := 0;
   Match_Began   : Ada.Calendar.Time;
   Match_Report  : Ada.Calendar.Time;

   function Ring_At (Pos : Long_Long_Integer) return Sample is
     (Match_Ring (Natural (Pos mod Long_Long_Integer (Match_Ring'Length))));

   --  Decode the newest part and look for the values
   procedure Match_Search is
      use Server.Decode;
      First : constant Long_Long_Integer := Long_Long_Integer'Max
        (Long_Long_Integer'Max (0, Match_Done_To - Long_Long_Integer (Match_Overlap)),
         Match_Pos - Long_Long_Integer (Match_Window'Length));
      N     : constant Natural := Natural (Match_Pos - First);
      Items : Item_Vectors.Vector;
      Used  : Integer;
      K     : Positive := 1;
   begin
      for I in 0 .. N - 1 loop
         Match_Window (I) := Ring_At (First + Long_Long_Integer (I));
      end loop;
      Server.Decode_Request.Decode
        (Match_Decoder, Match_Window.all, 0, N, Match_Job.Rate, Items,
         100_000, Used);
      Sort (Items);
      --  The values the decoder found, one after the other
      declare
         type Found_Value is record
            Value : Unsigned_32;
            At_Sample : Long_Long_Integer;
         end record;
         package Value_Vectors is new Ada.Containers.Vectors (Positive, Found_Value);
         Values : Value_Vectors.Vector;
      begin
         for It of Items loop
            if It.Kind in Data | Address | Id | Led then
               Values.Append ((It.Value, First + Long_Long_Integer (It.First)));
            end if;
         end loop;
         while K + Match_Job.Match_Count - 1 <= Natural (Values.Length) loop
            if Values (K).At_Sample >= Match_From then
               declare
                  Same : Boolean := True;
               begin
                  for J in 1 .. Match_Job.Match_Count loop
                     if Values (K + J - 1).Value /= Match_Job.Match_Values (J) then
                        Same := False;
                        exit;
                     end if;
                  end loop;
                  if Same then
                     Match_Found := Values (K).At_Sample;
                     exit;
                  end if;
               end;
            end if;
            K := K + 1;
         end loop;
      end;
      Match_Done_To := Match_Pos;
      --  A match that starts in the overlap may not be whole yet
      Match_From := Long_Long_Integer'Max
        (Match_From, Match_Pos - Long_Long_Integer (Match_Overlap));
   end Match_Search;

   procedure Match_Feed (Samples : Sample_Array) is
      R : constant Long_Long_Integer := Long_Long_Integer (Match_Ring'Length);
   begin
      for X of Samples loop
         Match_Ring (Natural (Match_Pos mod R)) := X;
         Match_Pos := Match_Pos + 1;
      end loop;
      if Match_Found < 0 and then Match_Pos - Match_Done_To >= Long_Long_Integer (Match_Step)
      then
         Match_Search;
      end if;
   end Match_Feed;

   function Match_Done return Boolean is
      use type Ada.Calendar.Time;
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   begin
      if Now >= Match_Report and then Match_Found < 0 then
         Match_Report := Now + 0.5;
         Inputs.Put ((Kind => Progress, Client => Match_Job.Client,
                      Streamed => Match_Pos, Done => Match_Job, others => <>));
      end if;
      return Jobs.Stop_Requested
        or else (Match_Found >= 0
                 and then Match_Pos >= Match_Found
                   + Long_Long_Integer (Match_Job.Samples - Match_Pre))
        or else (Match_Job.Run_For > 0.0
                 and then Now - Match_Began >= Match_Job.Run_For);
   end Match_Done;

   procedure Match_Begin (J : Job) is
      Rate : constant Long_Long_Integer := Long_Long_Integer (J.Rate);
   begin
      Match_Job := J;
      Match_Decoder := Read (To_String (J.Match_Decoder));
      Match_Overlap := Natural (Long_Long_Integer'Min
        (4_000_000, Long_Long_Integer'Max (4096, Rate / 50)));    --  20 ms
      Match_Step := Natural'Max (2 * Match_Overlap, 1_000_000);
      Match_Pre := Natural (Long_Long_Integer (J.Samples) * Long_Long_Integer (J.Pre) / 100);
      Match_Ring := new Sample_Array
        (0 .. J.Samples + Match_Step + Match_Overlap + 2_000_000 - 1);
      Match_Window := new Sample_Array
        (0 .. Match_Step + Match_Overlap + 2_000_000 - 1);
      Match_Pos := 0;
      Match_Done_To := 0;
      --  As the analyzer's own trigger: armed once there is all that
      --  should come before it
      Match_From := Long_Long_Integer (Match_Pre);
      Match_Found := -1;
      Match_Began := Ada.Calendar.Clock;
      Match_Report := Match_Began;
   end Match_Begin;

   --  The capture: around the match, or (stopped without one) the newest
   --  samples
   procedure Match_Finish (Result : in out Input) is
      R     : constant Long_Long_Integer := Long_Long_Integer (Match_Ring'Length);
      First : Long_Long_Integer;
   begin
      if Match_Found < 0 and then Match_Pos - Match_Done_To > 0 then
         Match_Search;     --  what came since the last look
      end if;
      if Match_Found >= 0 then
         First := Long_Long_Integer'Max
           (Long_Long_Integer'Max (0, Match_Found - Long_Long_Integer (Match_Pre)),
            Match_Pos - R);
         Result.Trigger := Natural (Match_Found - First);
      else
         First := Long_Long_Integer'Max (0, Match_Pos - Long_Long_Integer (Match_Job.Samples));
         Result.Trigger := -1;
      end if;
      Result.Count := Natural (Long_Long_Integer'Min
        (Long_Long_Integer (Match_Job.Samples), Match_Pos - First));
      for I in 0 .. Result.Count - 1 loop
         Result.Samples (I) := Ring_At (First + Long_Long_Integer (I));
      end loop;
      Result.Streamed := Match_Pos;
      Free (Match_Ring);
      Free (Match_Window);
   end Match_Finish;

   procedure Match_Simulated (J : Job; Result : in out Input) is
      Piece : Sample_Array_Access := new Sample_Array (0 .. 262_143);
      At_Sample : Unsigned_64 := 0;
   begin
      Match_Begin (J);
      while not Match_Done loop
         Kingst.Simulator.Generate (J.Rate, J.Channels, At_Sample, Piece.all);
         Match_Feed (Piece.all);
         At_Sample := At_Sample + Piece'Length;
      end loop;
      Free (Piece);
      Match_Finish (Result);
   end Match_Simulated;

   --  Where the stop condition is met after the trigger (or the start);
   --  the capture is cut a little after it, keeping a tenth as much
   --  again, at least 16 samples
   procedure Cut_At_Stop (J : Job; Result : in out Input) is
      From : constant Natural := Natural'Max (0, Result.Trigger);
   begin
      if J.Stop_On = No_Trigger or else Result.Count < 2
        or else From >= Result.Count - 1
      then
         return;
      end if;
      Result.Stop := Find (J.Stop_On, Result.Samples.all, From,
                           Result.Count - 1);
      if Result.Stop < 0 then
         return;
      end if;
      Result.Count := Natural'Min
        (Result.Count,
         Result.Stop + 1 + Natural'Max (16, (Result.Stop - From) / 10));
      Shrink (Result);
   end Cut_At_Stop;

   -- -------------------------------------------------------------------------
   --  The worker: runs one job at a time on the analyzer
   -- -------------------------------------------------------------------------

   task Worker;

   task body Worker is
      J : Job;
   begin
      loop
         Jobs.Get (J);
         declare
            Result : Input := (Kind => Job_Done, Client => J.Client,
                               Done => J, others => <>);
         begin
            --  The analyzer was unplugged, or lost power: open it again,
            --  which loads its firmware and bitstream as needed
            if Lost and then Source = Hardware then
               Analyzer.Close;
               Analyzer.Open (To_String (Firmware_Path));
               Lost := False;
            end if;
            case J.Kind is
               when Capture_Job =>
                  Result.Samples := new Sample_Array (0 .. J.Samples - 1);
                  if J.Match then
                     if Source = Simulated then
                        Match_Simulated (J, Result);
                     else
                        Match_Begin (J);
                        Analyzer.Stream_Chunks
                          (J.Rate, J.Channels, J.Threshold,
                           Match_Feed'Access, Match_Done'Access, Result.Streamed);
                        Match_Finish (Result);
                     end if;
                  elsif J.Gate then
                     if Source = Simulated then
                        Gate_Simulated (J, Result);
                     else
                        Gate_Begin (J, Result.Samples);
                        Analyzer.Stream_Chunks
                          (J.Rate, J.Channels, J.Threshold,
                           Gate_Feed'Access, Gate_Done'Access, Result.Streamed);
                        Gate_Finish (Result);
                     end if;
                     if Result.Count > 0 then
                        Shrink (Result);
                     end if;
                  elsif Source = Simulated then
                     Kingst.Simulator.Capture
                       (J.Rate, J.Channels, J.Trigger, J.Pre,
                        Result.Samples.all, Result.Trigger);
                     Result.Count := J.Samples;
                  elsif J.Streaming or else Source_Model.Memory_Gbit = 0 then
                     Watched := Result.Samples;
                     Watch_For := J.Stop_On;
                     Watched_To := 0;
                     Watch_Found := -1;
                     Analyzer.Capture_Stream
                       (J.Rate, J.Channels, J.Threshold,
                        Result.Samples.all, Result.Count,
                        (if J.Stop_On = No_Trigger then null
                         else Watch_Stream'Access),
                        Stream_Done'Access);
                  else
                     Analyzer.Capture_Buffer
                       (J.Rate, J.Channels, J.Threshold,
                        Result.Samples.all, Result.Count, Result.Trigger,
                        J.Trigger, J.Pre, J.Timeout,
                        Stop_Requested'Access);
                  end if;
                  if not J.Gate then
                     Cut_At_Stop (J, Result);
                  end if;

               when PWM_Job =>
                  if Source = Hardware then
                     Analyzer.Set_PWM (J.PWM_Ch, J.PWM_On, J.Frequency,
                                       J.Duty);
                  end if;

               when Pins_Job =>
                  if Source = Hardware then
                     Result.Pins := Analyzer.Pin_State;
                  end if;
            end case;
            Jobs.Finished;
            Inputs.Put (Result);
         exception
            when E : others =>
               if Exception_Identity (E) = Kingst.USB.USB_Error'Identity then
                  Lost := True;
               end if;
               Free (Result.Samples);
               Result.Ok := False;
               Result.Text := To_Unbounded_String
                 ("analyzer: " & Exception_Message (E)
                  & (if Lost then " (is it plugged in?)" else ""));
               Jobs.Finished;
               Inputs.Put (Result);
         end;
      end loop;
   end Worker;

   -- -------------------------------------------------------------------------
   --  Client tasks
   -- -------------------------------------------------------------------------

   --  Web: the client speaks WebSocket (see Server.Web), else plain lines
   task type Reader (Id : Client_Id; Web : Boolean) is
      entry Start (Sock : Socket_Type);
   end Reader;

   task body Reader is
      Input_Stream : Line_Reader;
   begin
      accept Start (Sock : Socket_Type) do
         Attach (Input_Stream, Sock);
      end Start;
      loop
         declare
            Text : constant String :=
              (if Web then Server.Web.Read_Message (Input_Stream)
               else Read_Line (Input_Stream));
         begin
            Inputs.Put ((Kind => Line, Client => Id,
                         Text => To_Unbounded_String (Text), others => <>));
         end;
      end loop;
   exception
      when others =>   --  the client closed, or its writer shut the socket
         Inputs.Put ((Kind => Disconnected, Client => Id, others => <>));
   end Reader;

   task type Writer (Box : not null access Outbox; Web : Boolean) is
      entry Start (Sock : Socket_Type);
   end Writer;

   task body Writer is
      S      : Socket_Type;
      Data   : Unbounded_String;
      Closed : Boolean;
   begin
      accept Start (Sock : Socket_Type) do
         S := Sock;
      end Start;
      loop
         Box.Get (Data, Closed);
         exit when Closed;
         begin
            if Web then
               Server.Web.Send_Frames (S, To_String (Data));
            else
               Send_All (S, To_String (Data));
            end if;
         exception
            when others =>
               --  The client is gone: wake its reader, which reports it,
               --  then wait for the session loop to close the box
               begin
                  Shutdown_Socket (S);
               exception
                  when Socket_Error => null;
               end;
               loop
                  Box.Get (Data, Closed);
                  exit when Closed;
               end loop;
               exit;
         end;
      end loop;
      Close_Socket (S);
   exception
      when Socket_Error => null;
   end Writer;

   type Reader_Access is access Reader;
   type Writer_Access is access Writer;

   procedure Free is new Ada.Unchecked_Deallocation (Reader, Reader_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Writer, Writer_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Outbox, Outbox_Access);

   type Client is record
      Box       : Outbox_Access;
      Read_Task : Reader_Access;
      Send_Task : Writer_Access;
   end record;

   package Client_Maps is new Ada.Containers.Ordered_Maps (Client_Id, Client);
   package Client_Lists is new Ada.Containers.Doubly_Linked_Lists (Client);

   --  Client numbers, shared by the acceptors
   protected Client_Numbers is
      procedure Next (Id : out Client_Id);
   private
      Last : Natural := 0;
   end Client_Numbers;

   protected body Client_Numbers is
      procedure Next (Id : out Client_Id) is
      begin
         Last := Last + 1;
         Id   := Client_Id (Last);
      end Next;
   end Client_Numbers;

   --  Accepts connections and announces them to the session loop.  On the
   --  web port it answers HTTP requests itself, and announces those that
   --  become WebSocket connections.
   task type Acceptor is
      entry Start (Listener : Socket_Type; Web : Boolean; Root : String);
   end Acceptor;

   task body Acceptor is
      Listening : Socket_Type;
      Is_Web    : Boolean := False;
      Web_Root  : Unbounded_String;
      Sock      : Socket_Type;
      Peer      : Sock_Addr_Type;
      Id        : Client_Id;
   begin
      accept Start (Listener : Socket_Type; Web : Boolean; Root : String) do
         Listening := Listener;
         Is_Web    := Web;
         Web_Root  := To_Unbounded_String (Root);
      end Start;
      loop
         Accept_Socket (Listening, Sock, Peer);
         if not Is_Web then
            Client_Numbers.Next (Id);
            Inputs.Put ((Kind => Connected, Client => Id,
                         Text => To_Unbounded_String (Image (Peer)),
                         Sock => Sock, Web => False, others => <>));
         else
            begin
               --  A client that sends no request must not hold up others
               Set_Socket_Option (Sock, Socket_Level, (Receive_Timeout, 5.0));
               if Server.Web.Answer (Sock, To_String (Web_Root)) then
                  Set_Socket_Option (Sock, Socket_Level,
                                     (Receive_Timeout, 0.0));
                  Client_Numbers.Next (Id);
                  Inputs.Put ((Kind => Connected, Client => Id,
                               Text => To_Unbounded_String (Image (Peer)),
                               Sock => Sock, Web => True, others => <>));
               else
                  Close_Socket (Sock);
               end if;
            exception
               when others =>
                  Close_Socket (Sock);
            end;
         end if;
      end loop;
   exception
      when E : others =>
         Ada.Text_IO.Put_Line ("accepting stopped: " & Exception_Message (E));
   end Acceptor;

   -- -------------------------------------------------------------------------

   procedure Run
     (Listener     : GNAT.Sockets.Socket_Type;
      Web_Listener : GNAT.Sockets.Socket_Type := GNAT.Sockets.No_Socket;
      Web_Root     : String := "") is separate;

end Server.Session;
