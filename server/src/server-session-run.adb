-- ***************************************************************************
--                      LogicBridge Server - Session Loop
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

--  The session loop: clients come and go, their requests run one at a
--  time, and the worker's results come back here to be sent.


with Ada.Strings.Fixed;

with Kingst.VCD;
with Server.Decode;
with Server.Decode_Request;

separate (Server.Session)
procedure Run
  (Listener     : GNAT.Sockets.Socket_Type;
   Web_Listener : GNAT.Sockets.Socket_Type := GNAT.Sockets.No_Socket;
   Web_Root     : String := "")
is
   Clients : Client_Maps.Map;
   Dead    : Client_Lists.List;   --  gone; freed once their tasks end
   Current : Client_Id := 1;      --  the client whose request runs

   Capture : Server.Captures.Capture;
   Capture_Threshold : Float := 1.6;
   Capture_Trigger   : Trigger_Spec := No_Trigger;
   Capture_Stop_On   : Trigger_Spec := No_Trigger;
   Capture_Stop      : Integer := -1;
   Capture_Streamed  : Long_Long_Integer := 0;   --  a gated capture's stream

   Max_View_Columns : constant := 100_000;
   Max_Raw_Samples  : constant := 1_000_000;
   Max_Items        : constant := 100_000;

   procedure Say (Text : String) is
   begin
      Ada.Text_IO.Put_Line (Text);
      Ada.Text_IO.Flush;
   end Say;

   function Object (Key, Value : String) return JSON_Value is
      Result : constant JSON_Value := Create_Object;
   begin
      Set_Field (Result, Key, Value);
      return Result;
   end Object;

   --  To every client
   procedure Notify_All (Message : JSON_Value) is
      Data : constant String := Encode (Message);
   begin
      for C of Clients loop
         C.Box.Put (Data, Is_Event => True);
      end loop;
   end Notify_All;

   procedure Send_Reply (To : Client_Id; Data : String) is
   begin
      if Clients.Contains (To) then
         Clients (To).Box.Put (Data, Is_Event => False);
      end if;
   end Send_Reply;

   function Model_Object return JSON_Value is
      Result : constant JSON_Value := Create_Object;
   begin
      Set_Field (Result, "name", Source_Model.Name);
      Set_Field (Result, "channels", Source_Model.Channels);
      Set_Field (Result, "max_rate", Integer (Source_Model.Max_Rate));
      Set_Field (Result, "memory_gbit", Source_Model.Memory_Gbit);
      Set_Field (Result, "made", To_String (Source_Made));
      return Result;
   end Model_Object;

   --  The capture's members, or null if there is none
   function Capture_Object return JSON_Value is
      Result : constant JSON_Value := Create_Object;
   begin
      if Is_Empty (Capture) then
         return JSON_Null;
      end if;
      Set_Field (Result, "id", Id (Capture));
      Set_Field (Result, "rate", Integer (Rate (Capture)));
      Set_Field (Result, "samples", Count (Capture));
      Set_Field (Result, "channels", Integer (Channels (Capture)));
      Set_Field (Result, "threshold", To_JSON (Capture_Threshold));
      Set_Field (Result, "trigger", Image (Capture_Trigger));
      if Trigger_Sample (Capture) >= 0 then
         Set_Field (Result, "trigger_sample", Trigger_Sample (Capture));
      else
         Set_Field (Result, "trigger_sample", JSON_Null);
      end if;
      Set_Field (Result, "stop_on", Image (Capture_Stop_On));
      Set_Field (Result, "segments", Segment_Count (Capture));
      if Segment_Count (Capture) > 0 then
         Set_Field (Result, "stream_seconds", To_JSON
           (Float (Capture_Streamed) / Float (Rate (Capture))));
      end if;
      if Capture_Stop >= 0 then
         Set_Field (Result, "stop_sample", Capture_Stop);
      else
         Set_Field (Result, "stop_sample", JSON_Null);
      end if;
      return Result;
   end Capture_Object;

   function Busy_Image return String is
     (if not Jobs.Busy then ""
      else (case Jobs.Running is
               when Capture_Job => "capture",
               when PWM_Job     => "pwm",
               when Pins_Job    => "pins"));

   procedure Hello (Id : Client_Id) is
      Message : constant JSON_Value := Object ("event", "hello");
   begin
      Set_Field (Message, "protocol", Integer (Protocol_Version));
      Set_Field (Message, "version", Server.Version);
      Set_Field (Message, "source",
                 (if Source = Hardware then "usb" else "sim"));
      Set_Field (Message, "client", Integer (Id));
      Set_Field (Message, "model", Model_Object);
      Set_Field (Message, "capture", Capture_Object);
      Set_Field (Message, "busy", Busy_Image);
      Clients (Id).Box.Put (Encode (Message), Is_Event => False);
   end Hello;

   -- ----------------------------------------------------------------------
   --  Request members
   -- ----------------------------------------------------------------------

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

   --  The members of decode requests that name channels
   type Name_List is array (Positive range <>) of String (1 .. 4);
   Line_Names : constant Name_List :=
     ("ch  ", "sda ", "scl ", "clk ", "data", "cs  ", "bclk", "ws  ");

   procedure Need_Capture is
   begin
      if Server.Captures.Is_Empty (Capture) then
         raise Request_Error with "no capture yet";
      end if;
   end Need_Capture;

   --  "first" and "last" (exclusive), defaulting to the whole capture
   procedure Get_Range
     (Request : JSON_Value; First, Last : out Natural)
   is
      Count : constant Natural := Server.Captures.Count (Capture);
   begin
      Need_Capture;
      First := Optional_Integer (Request, "first", 0);
      Last  := Optional_Integer (Request, "last", Count);
      if First >= Last or else Last > Count then
         raise Request_Error with "need 0 <= first < last <=" & Count'Image;
      end if;
   end Get_Range;

   function Seconds (Samples : Natural) return JSON_Value is
     (To_JSON (Float (Samples)
               / Float (Server.Captures.Rate (Capture))));

   -- ----------------------------------------------------------------------
   --  Requests
   -- ----------------------------------------------------------------------

   --  Worker requests are answered later, from Finish; Deferred says so
   procedure Execute
     (Request  : JSON_Value;
      Reply    : JSON_Value;
      Payload  : out Unbounded_String;
      Binary   : out Boolean;
      Deferred : out Boolean)
   is
      Cmd : constant String := String_Field (Request, "cmd");

      procedure Start_Job (J : in out Job) is
      begin
         if Jobs.Busy then
            raise Request_Error with "busy: " & Busy_Image;
         end if;
         J.Client := Current;
         J.Request := To_Unbounded_String
           (if Has_Field (Request, "id")
            then Write (JSON_Value'(Get (Request, "id"))) else "null");
         Jobs.Put (J);
         Deferred := True;
      end Start_Job;
   begin
      Binary := False;
      Deferred := False;

      if Cmd = "status" then
         Set_Field (Reply, "model", Model_Object);
         Set_Field (Reply, "capture", Capture_Object);
         Set_Field (Reply, "busy", Busy_Image);

      elsif Cmd = "capture" then
         declare
            J : Job := (Kind => Capture_Job, others => <>);
            Rate : constant Float :=
              Optional_Number (Request, "rate", 1.0E6);
         begin
            if Rate < 1.0 or else Rate > Float (Source_Model.Max_Rate) then
               raise Request_Error with "rate out of range";
            end if;
            J.Samples := Optional_Integer (Request, "samples", 1_000_000);
            if J.Samples not in 16 .. Max_Capture_Samples then
               raise Request_Error with "samples must be 16 .."
                 & Integer'Image (Max_Capture_Samples);
            end if;
            J.Channels := Channel_Mask
              (Optional_Integer (Request, "channels", 16#FFFF#)
               mod 16#1_0000#);
            if J.Channels = 0 then
               raise Request_Error with "no channels";
            end if;
            J.Threshold := Optional_Number (Request, "threshold", 1.6);
            begin
               J.Trigger := Value
                 (if Has_Field (Request, "trigger")
                  then String_Field (Request, "trigger") else "");
            exception
               when E : Constraint_Error =>
                  raise Request_Error with "trigger: " & Exception_Message (E);
            end;
            begin
               J.Stop_On := Value
                 (if Has_Field (Request, "stop_on")
                  then String_Field (Request, "stop_on") else "");
            exception
               when E : Constraint_Error =>
                  raise Request_Error with "stop_on: " & Exception_Message (E);
            end;
            --  Triggered on decoded data: "match": {"decoder": {a decode
            --  request}, "values": [the values, one after the other]}
            if Has_Field (Request, "match") then
               declare
                  M : constant JSON_Value := Get (Request, "match");
               begin
                  if Kind (M) /= JSON_Object_Type
                    or else not Has_Field (M, "decoder")
                    or else Kind (Get (M, "decoder")) /= JSON_Object_Type
                    or else not Has_Field (M, "values")
                    or else Kind (Get (M, "values")) /= JSON_Array_Type
                  then
                     raise Request_Error with
                       "match: needs a decoder (a decode request) and values";
                  end if;
                  declare
                     Decoder : constant JSON_Value := Get (M, "decoder");
                     Values  : constant JSON_Array := Get (M, "values");
                     Items   : Server.Decode.Item_Vectors.Vector;
                     Dummy   : constant Sample_Array (0 .. 15) := (others => 0);
                     Used    : Integer;
                  begin
                     if Length (Values) not in 1 .. Max_Match_Values then
                        raise Request_Error with "match: 1 .. 64 values";
                     end if;
                     for I in 1 .. Length (Values) loop
                        if Kind (Get (Values, I)) /= JSON_Int_Type
                          or else Integer'(Get (Get (Values, I))) < 0
                        then
                           raise Request_Error with
                             "match: the values must be whole numbers";
                        end if;
                        J.Match_Values (I) :=
                          Unsigned_32 (Integer'(Get (Get (Values, I))));
                     end loop;
                     J.Match_Count := Length (Values);
                     --  The decoder tried on nothing, for its errors now
                     Server.Decode_Request.Decode
                       (Decoder, Dummy, 0, 16,
                        Unsigned_64 (Rate), Items, 10, Used);
                     J.Match := True;
                     J.Match_Decoder := To_Unbounded_String (Write (Decoder));
                     --  Its lines must be captured: the members that name
                     --  channels
                     declare
                        procedure Line (Name : String) is
                        begin
                           if Has_Field (Decoder, Name)
                             and then Kind (Get (Decoder, Name)) = JSON_Int_Type
                             and then Integer'(Get (Decoder, Name)) in Channel_Index
                           then
                              J.Channels := J.Channels
                                or Shift_Left (1, Integer'(Get (Decoder, Name)));
                           end if;
                        end Line;
                     begin
                        for Name of Line_Names loop
                           Line (Ada.Strings.Fixed.Trim (Name, Ada.Strings.Right));
                        end loop;
                     end;
                     J.Run_For := Duration
                       (Float'Max (0.0, Optional_Number (Request, "duration", 0.0)));
                  end;
               end;
            end if;
            J.Gate := Optional_Boolean (Request, "gate", False) and then not J.Match;
            if J.Gate then
               if Image (J.Trigger) = "" or else Image (J.Stop_On) = "" then
                  raise Request_Error with
                    "gate: needs a trigger (where a segment starts) and "
                    & "stop_on (where it ends)";
               end if;
               declare
                  --  By default 100 us, enough for a decoder to see the
                  --  line idle before a UART frame at 115200 baud
                  Margin : constant Integer := Optional_Integer
                    (Request, "margin",
                     Integer'Max (32, Integer (Rate * 100.0E-6)));
               begin
                  if Margin not in 0 .. 1_048_576 then
                     raise Request_Error with "margin must be 0 .. 1048576";
                  end if;
                  J.Margin := Margin;
               end;
               J.Run_For := Duration
                 (Float'Max (0.0, Optional_Number (Request, "duration", 0.0)));
               J.Max_Segments :=
                 Natural'Max (0, Optional_Integer (Request, "max_segments", 0));
            end if;
            --  The stop condition is found in the samples, and with a gate
            --  the start too: their channels must be captured
            for Ch in Channel_Index loop
               if J.Stop_On (Ch) /= Dont_Care
                 or else (J.Gate and then J.Trigger (Ch) /= Dont_Care)
               then
                  J.Channels := J.Channels or Shift_Left (1, Ch);
               end if;
            end loop;
            J.Pre := Natural'Min
              (100, Natural'Max (0, Optional_Integer (Request, "pre", 10)));
            J.Streaming := Optional_Boolean (Request, "stream", False);
            declare
               Timeout : constant Float :=
                 Optional_Number (Request, "timeout", 0.0);
            begin
               J.Timeout := (if Timeout <= 0.0 then 86_400.0
                             else Duration (Timeout));
            end;
            if Source = Hardware then
               J.Rate := Analyzer.Effective_Rate (Unsigned_64 (Rate));
            else
               J.Rate := Unsigned_64 (Rate);
            end if;
            Start_Job (J);

            --  Tell everyone a capture is running
            declare
               Event : constant JSON_Value := Object ("event", "capturing");
            begin
               Set_Field (Event, "rate", Integer (J.Rate));
               Set_Field (Event, "samples", J.Samples);
               Set_Field (Event, "channels", Integer (J.Channels));
               Set_Field (Event, "trigger", Image (J.Trigger));
               Set_Field (Event, "stop_on", Image (J.Stop_On));
               Set_Field (Event, "gate", J.Gate);
               Set_Field (Event, "match", J.Match);
               Notify_All (Event);
            end;
         end;

      elsif Cmd = "stop" then
         Jobs.Request_Stop;

      elsif Cmd = "pwm" then
         declare
            J  : Job := (Kind => PWM_Job, others => <>);
            Ch : constant Integer := Integer_Field (Request, "ch");
         begin
            if Ch not in PWM_Channel then
               raise Request_Error with "ch must be 1 or 2";
            end if;
            J.PWM_Ch := Ch;
            J.PWM_On := Boolean_Field (Request, "on");
            J.Frequency := Optional_Number (Request, "freq", 1_000.0);
            J.Duty := Optional_Number (Request, "duty", 50.0);
            if J.Frequency not in 1.0 .. 20.0E6
              or else J.Duty not in 0.0 .. 100.0
            then
               raise Request_Error with "freq 1 .. 20e6 Hz, duty 0 .. 100";
            end if;
            Start_Job (J);
         end;

      elsif Cmd = "pins" then
         declare
            J : Job := (Kind => Pins_Job, others => <>);
         begin
            Start_Job (J);
         end;

      elsif Cmd = "view" then
         declare
            First, Last : Natural;
         begin
            Get_Range (Request, First, Last);
            declare
               Width : constant Natural := Natural'Min
                 (Natural'Min (Max_View_Columns, Last - First),
                  Natural'Max (1, Integer_Field (Request, "width")));
               Columns : Server.Captures.Summary_Array (0 .. Width - 1);
               Data    : String (1 .. 4 * Width);
            begin
               Server.Captures.View (Capture, First, Last, Columns);
               for J in Columns'Range loop
                  Data (4 * J + 1) := Character'Val
                    (Columns (J).Any_High and 16#FF#);
                  Data (4 * J + 2) := Character'Val
                    (Shift_Right (Columns (J).Any_High, 8));
                  Data (4 * J + 3) := Character'Val
                    (Columns (J).All_High and 16#FF#);
                  Data (4 * J + 4) := Character'Val
                    (Shift_Right (Columns (J).All_High, 8));
               end loop;
               Set_Field (Reply, "first", First);
               Set_Field (Reply, "last", Last);
               Set_Field (Reply, "width", Width);
               Set_Field (Reply, "capture", Server.Captures.Id (Capture));
               Payload := To_Unbounded_String (Data);
               Binary := True;
            end;
         end;

      elsif Cmd = "samples" then
         declare
            First, Last : Natural;
         begin
            Get_Range (Request, First, Last);
            if Last - First > Max_Raw_Samples then
               raise Request_Error with "at most" & Max_Raw_Samples'Image
                 & " samples at a time";
            end if;
            declare
               S    : constant Sample_Array_Access :=
                 Server.Captures.Samples (Capture);
               Data : String (1 .. 2 * (Last - First));
            begin
               for I in First .. Last - 1 loop
                  Data (2 * (I - First) + 1) :=
                    Character'Val (S (I) and 16#FF#);
                  Data (2 * (I - First) + 2) :=
                    Character'Val (Shift_Right (S (I), 8));
               end loop;
               Set_Field (Reply, "first", First);
               Set_Field (Reply, "last", Last);
               Payload := To_Unbounded_String (Data);
               Binary := True;
            end;
         end;

      elsif Cmd = "measure" then
         declare
            First, Last : Natural;
            Ch : constant Channel_Index := Channel_Field (Request, "ch");
         begin
            Get_Range (Request, First, Last);
            declare
               M : constant Server.Captures.Measurement :=
                 Server.Captures.Measure (Capture, Ch, First, Last);
               procedure Put (Name : String; Samples : Natural) is
               begin
                  if Samples = 0 then
                     Set_Field (Reply, Name, JSON_Null);
                  else
                     Set_Field (Reply, Name, Seconds (Samples));
                  end if;
               end Put;
            begin
               Set_Field (Reply, "ch", Ch);
               Set_Field (Reply, "first", First);
               Set_Field (Reply, "last", Last);
               Set_Field (Reply, "rising", M.Rising);
               Set_Field (Reply, "falling", M.Falling);
               Set_Field (Reply, "duty", To_JSON
                            (100.0 * Float (M.High_Samples)
                             / Float (Last - First)));
               if M.Rise_Span > 0 then
                  Set_Field (Reply, "freq", To_JSON
                    (Float (M.Rise_Intervals)
                     * Float (Server.Captures.Rate (Capture))
                     / Float (M.Rise_Span)));
               else
                  Set_Field (Reply, "freq", JSON_Null);
               end if;
               Put ("period_min", M.Min_Period);
               Put ("period_max", M.Max_Period);
               Put ("high_min", M.Min_High);
               Put ("high_max", M.Max_High);
               Put ("low_min", M.Min_Low);
               Put ("low_max", M.Max_Low);
            end;
         end;

      elsif Cmd = "pulse" then
         --  The pulse at a sample: the run it is in, and with the run
         --  after it (or before) its period
         declare
            Ch : constant Channel_Index := Channel_Field (Request, "ch");
            Where : Integer;
            First, Last, Other_First, Other_Last : Natural;
            Total : Natural;              --  the stretch's end
            S_First : Natural;            --  and its start
            High  : Boolean;

            procedure Put (Name : String; Samples : Natural; Known : Boolean) is
            begin
               if Known then
                  Set_Field (Reply, Name, Seconds (Samples));
               else
                  Set_Field (Reply, Name, JSON_Null);
               end if;
            end Put;
         begin
            Need_Capture;
            Where := Integer_Field (Request, "at");
            if Where not in 0 .. Count (Capture) - 1 then
               raise Request_Error with "at must be a sample of the capture";
            end if;
            Run_At (Capture, Ch, Where, First, Last);
            --  The pulse's stretch: the capture, or its segment
            Stretch_At (Capture, Where, S_First, Total);
            High := (Samples (Capture) (Where) and Shift_Left (1, Ch)) /= 0;
            Set_Field (Reply, "ch", Ch);
            Set_Field (Reply, "level", Integer'(if High then 1 else 0));
            Set_Field (Reply, "first", First);
            Set_Field (Reply, "last", Last);
            --  A run the capture cuts short has no known width
            Put ("width", Last - First, First > S_First and then Last < Total);
            Set_Field (Reply, "period", JSON_Null);
            Set_Field (Reply, "freq", JSON_Null);
            Set_Field (Reply, "duty", JSON_Null);
            if First > S_First and then Last < Total then
               --  With the run after it, or else the one before
               Run_At (Capture, Ch, Last, Other_First, Other_Last);
               if Other_Last = Total then
                  Run_At (Capture, Ch, First - 1, Other_First, Other_Last);
               end if;
               if Other_First > S_First and then Other_Last < Total then
                  declare
                     This  : constant Natural := Last - First;
                     Other : constant Natural := Other_Last - Other_First;
                  begin
                     Put ("period", This + Other, True);
                     Set_Field (Reply, "freq", To_JSON
                       (Float (Rate (Capture)) / Float (This + Other)));
                     Set_Field (Reply, "duty", To_JSON
                       (100.0 * Float (if High then This else Other)
                        / Float (This + Other)));
                  end;
               end if;
            end if;
         end;

      elsif Cmd = "edge" then
         --  The next edge after a sample, or the one before it
         declare
            Ch    : constant Channel_Index := Channel_Field (Request, "ch");
            From  : Integer;
            First, Last : Natural;
            Total : Natural;
            Dir   : constant String :=
              (if Has_Field (Request, "dir") then String_Field (Request, "dir")
               else "next");
         begin
            Need_Capture;
            Total := Count (Capture);
            From := Integer'Max (0, Integer'Min
              (Total - 1, Integer_Field (Request, "from")));
            Set_Field (Reply, "ch", Ch);
            Set_Field (Reply, "sample", JSON_Null);
            --  A join between segments is not an edge: the search goes on
            --  in the next (or the one before)
            if Dir = "next" then
               declare
                  P : Natural := From;
                  S_First, S_Last : Natural;
               begin
                  loop
                     Run_At (Capture, Ch, P, First, Last);
                     Stretch_At (Capture, P, S_First, S_Last);
                     if Last < S_Last then
                        Set_Field (Reply, "sample", Last);
                        exit;
                     end if;
                     exit when S_Last >= Total;
                     P := S_Last;
                  end loop;
               end;
            elsif Dir = "previous" then
               declare
                  P : Natural := From;
                  S_First, S_Last : Natural;
               begin
                  while P > 0 loop
                     Run_At (Capture, Ch, P - 1, First, Last);
                     Stretch_At (Capture, P - 1, S_First, S_Last);
                     if First > S_First then
                        Set_Field (Reply, "sample", First);
                        exit;
                     end if;
                     P := S_First;
                  end loop;
               end;
            else
               raise Request_Error with "dir must be next or previous";
            end if;
         end;

      elsif Cmd = "decode" then
         declare
            use Server.Decode;
            First, Last : Natural;
            Whole_First, Whole_Last : Natural;
            Found    : Natural := 0;
            Protocol : constant String := String_Field (Request, "protocol");
            S        : Sample_Array_Access;
            Items    : Item_Vectors.Vector;
            List     : JSON_Array;
         begin
            Get_Range (Request, Whole_First, Whole_Last);
            S := Server.Captures.Samples (Capture);

            --  Each segment of a gated capture by itself, so that nothing
            --  is decoded across a join
            for Part of Server.Captures.Parts (Capture, Whole_First, Whole_Last)
            loop
               First := Part.First;
               Last := Part.Last;
               Items.Clear;

               declare
                  Used : Integer;
               begin
                  Server.Decode_Request.Decode
                    (Request, S.all, First, Last,
                     Server.Captures.Rate (Capture), Items, Max_Items, Used);
                  if Used >= 0 then
                     Set_Field (Reply, "timeout", Used);
                  end if;
               end;

               Sort (Items);
               for It of Items loop
                  declare
                     O : constant JSON_Value := Create_Object;
                  begin
                     Set_Field (O, "k", (case It.Kind is
                                            when Start    => "start",
                                            when Stop     => "stop",
                                            when Address  => "address",
                                            when Data     => "data",
                                            when Reset    => "reset",
                                            when Id       => "id",
                                            when Control  => "dlc",
                                            when Checksum => "crc",
                                            when Ack_Slot => "ack",
                                            when Led      => "led"));
                     Set_Field (O, "ch", It.Line);
                     Set_Field (O, "s", First + It.First);
                     Set_Field (O, "e", First + It.Last);
                     if It.Kind in Address | Data | Id | Control | Checksum | Led
                     then
                        Set_Field (O, "v", Integer (It.Value));
                     end if;
                     case It.Kind is
                        when Id =>
                           Set_Field (O, "ext", It.Extended);
                           Set_Field (O, "rtr", It.Remote);
                        when Reset | Ack_Slot =>
                           if Protocol /= "ws2812" then
                              Set_Field (O, "ack", It.Ack);
                           end if;
                        when Led =>
                           Set_Field (O, "n", It.Index);
                        when others =>
                           null;
                     end case;
                     if Protocol = "i2c" and then It.Kind in Address | Data then
                        Set_Field (O, "ack", It.Ack);
                        if It.Kind = Address then
                           Set_Field (O, "rw", (if It.Read then "r" else "w"));
                        end if;
                     end if;
                     if Protocol = "i2s" then
                        Set_Field (O, "lr", (if It.Right then "r" else "l"));
                     end if;
                     if It.Error /= None then
                        Set_Field (O, "err", (case It.Error is
                                                 when Parity  => "parity",
                                                 when Framing => "framing",
                                                 when Stuff   => "stuff",
                                                 when CRC     => "crc",
                                                 when Timing  => "timing",
                                                 when None    => ""));
                     end if;
                     Append (List, O);
                  end;
               end loop;
               Found := Found + Natural (Items.Length);
               exit when Found >= Max_Items;
            end loop;
            Set_Field (Reply, "items", Create (List));
            Set_Field (Reply, "truncated", Found >= Max_Items);
         end;

      elsif Cmd = "segments" then
         --  A gated capture's segments, as a payload of 24 bytes each, all
         --  least significant byte first: its first sample, the one after
         --  its last, where the start condition was (32 bits each), where
         --  the stop condition was (32 bits, -1 if it was cut off), and
         --  where its first sample was in the stream, counted from the
         --  first start condition (64 bits, signed)
         declare
            Segs  : constant Segment_Vectors.Vector := Segments (Capture);
            Limit : constant := 1_000_000;
            N     : constant Natural := Natural'Min (Natural (Segs.Length), Limit);
            Data  : String (1 .. 24 * N);
            P     : Natural := 0;
            Zero  : Long_Long_Integer := 0;

            procedure Put (Value : Unsigned_64; Bytes : Positive) is
               V : Unsigned_64 := Value;
            begin
               for B in 1 .. Bytes loop
                  P := P + 1;
                  Data (P) := Character'Val (V and 16#FF#);
                  V := Shift_Right (V, 8);
               end loop;
            end Put;

            function Signed (X : Long_Long_Integer) return Unsigned_64 is
              (if X >= 0 then Unsigned_64 (X)
               else not Unsigned_64 (-(X + 1)));
         begin
            Need_Capture;
            if not Segs.Is_Empty then
               Zero := Stream_Position (Capture, Segs.First_Element.Start);
            end if;
            for K in 1 .. N loop
               declare
                  G : constant Segment := Segs (K);
               begin
                  Put (Unsigned_64 (G.First), 4);
                  Put (Unsigned_64 (G.Last), 4);
                  Put (Unsigned_64 (G.Start), 4);
                  Put (Signed (Long_Long_Integer (G.Stop)), 4);
                  Put (Signed (G.At_Sample - Zero), 8);
               end;
            end loop;
            Set_Field (Reply, "count", N);
            Set_Field (Reply, "truncated", Natural (Segs.Length) > Limit);
            Payload := To_Unbounded_String (Data);
            Binary := True;
         end;

      elsif Cmd = "save" then
         declare
            First, Last : Natural;
            Path : constant String := String_Field (Request, "path");
         begin
            Get_Range (Request, First, Last);
            declare
               Names : Kingst.VCD.Name_List := Kingst.VCD.No_Names;
            begin
               --  "names": {"1": "TX", ...}
               if Has_Field (Request, "names") then
                  for Ch in Channel_Index loop
                     declare
                        Key : constant String :=
                          Ada.Strings.Fixed.Trim (Ch'Image, Ada.Strings.Left);
                        Set : constant JSON_Value := Get (Request, "names");
                     begin
                        if Kind (Set) = JSON_Object_Type
                          and then Has_Field (Set, Key)
                          and then Kind (Get (Set, Key)) = JSON_String_Type
                        then
                           Names (Ch) := To_Unbounded_String
                             (String'(Get (Set, Key)));
                        end if;
                     end;
                  end loop;
               end if;
               declare
                  --  The real times, across a gated capture's gaps
                  function Position (Index : Natural) return Long_Long_Integer
                  is (Stream_Position (Capture, First + Index)
                      - Stream_Position (Capture, First));
               begin
                  Kingst.VCD.Write
                    (Path, Server.Captures.Samples (Capture) (First .. Last - 1),
                     Server.Captures.Rate (Capture),
                     Server.Captures.Channels (Capture), Names,
                     (if Segment_Count (Capture) > 0 then Position'Access
                      else null));
               end;
            end;
            Set_Field (Reply, "path", Path);
         end;

      else
         raise Request_Error with "unknown cmd """ & Cmd & """";
      end if;
   end Execute;

   procedure Handle (Text : String) is
      Request  : JSON_Value;
      Reply    : constant JSON_Value := Create_Object;
      Payload  : Unbounded_String;
      Binary   : Boolean := False;
      Deferred : Boolean := False;

      procedure Fail (Message : String) is
      begin
         Set_Field (Reply, "ok", False);
         Set_Field (Reply, "error", Message);
         Binary := False;
         Deferred := False;
      end Fail;
   begin
      Set_Field (Reply, "id", JSON_Null);
      begin
         Request := Read (Text);
         if Kind (Request) /= JSON_Object_Type then
            raise Request_Error with "a request must be a JSON object";
         end if;
         if Has_Field (Request, "id") then
            Set_Field (Reply, "id", JSON_Value'(Get (Request, "id")));
         end if;
         Set_Field (Reply, "ok", True);
         Execute (Request, Reply, Payload, Binary, Deferred);
      exception
         when E : Request_Error =>
            Fail (Exception_Message (E));
         when E : Constraint_Error =>
            Fail ("invalid value: " & Exception_Message (E));
         when E : others =>
            Fail (Exception_Name (E) & ": " & Exception_Message (E));
      end;

      if not Deferred then
         Send_Reply (Current, (if Binary then Encode (Reply,
                                                      To_String (Payload))
                               else Encode (Reply)));
      end if;
   end Handle;

   --  A worker job has ended: answer the request that started it
   procedure Finish (Item : in out Input) is
      Reply : constant JSON_Value := Create_Object;
   begin
      Set_Field (Reply, "id", Read (To_String (Item.Done.Request)));
      Set_Field (Reply, "ok", Item.Ok);
      if not Item.Ok then
         Set_Field (Reply, "error", To_String (Item.Text));
         if Item.Done.Kind = Capture_Job then
            Notify_All (Object ("event", "capture_failed"));
         end if;
      else
         case Item.Done.Kind is
            when Capture_Job =>
               if Item.Count = 0 then
                  Free (Item.Samples);
                  Set_Field (Reply, "ok", False);
                  Set_Field (Reply, "error",
                             (if Item.Done.Gate
                              then "no segment: the start condition never came"
                              else "no samples captured"));
                  Notify_All (Object ("event", "capture_failed"));
               else
                  Server.Captures.Set
                    (Capture, Item.Samples, Item.Count, Item.Done.Rate,
                     Item.Done.Channels, Item.Trigger);
                  Capture_Threshold := Item.Done.Threshold;
                  Capture_Trigger := Item.Done.Trigger;
                  Capture_Stop_On := Item.Done.Stop_On;
                  Capture_Stop := Item.Stop;
                  Set_Segments (Capture, Item.Segs);
                  Capture_Streamed := Item.Streamed;
                  Set_Field (Reply, "capture", Capture_Object);
                  declare
                     Event : constant JSON_Value := Object ("event", "capture");
                  begin
                     Set_Field (Event, "capture", Capture_Object);
                     Notify_All (Event);
                  end;
                  Say ("capture" & Server.Captures.Id (Capture)'Image & ":"
                       & Item.Count'Image & " samples");
               end if;
            when PWM_Job =>
               null;
            when Pins_Job =>
               Set_Field (Reply, "pins", Integer (Item.Pins));
         end case;
      end if;
      Send_Reply (Item.Client, Encode (Reply));
   end Finish;

   --  Free clients that are gone once their tasks have ended
   procedure Reap is
      use Client_Lists;
      Position : Cursor := Dead.First;
      Next     : Cursor;
   begin
      while Has_Element (Position) loop
         Next := Client_Lists.Next (Position);
         declare
            C : Client := Element (Position);
         begin
            if C.Read_Task'Terminated and then C.Send_Task'Terminated then
               Free (C.Read_Task);
               Free (C.Send_Task);
               Free (C.Box);
               Dead.Delete (Position);
            end if;
         end;
         Position := Next;
      end loop;
   end Reap;

   procedure Process (Item : in out Input) is
   begin
      case Item.Kind is
         when Connected =>
            Reap;
            declare
               C : Client;
            begin
               C.Box       := new Outbox;
               C.Send_Task := new Writer (C.Box, Item.Web);
               C.Read_Task := new Reader (Item.Client, Item.Web);
               C.Send_Task.Start (Item.Sock);
               C.Read_Task.Start (Item.Sock);
               Clients.Insert (Item.Client, C);
            end;
            Say ("client" & Item.Client'Image & " connected from "
                 & To_String (Item.Text) & (if Item.Web then " (web)" else ""));
            Hello (Item.Client);

         when Line =>
            if Clients.Contains (Item.Client) then
               Current := Item.Client;
               Handle (To_String (Item.Text));
            end if;

         when Disconnected =>
            if Clients.Contains (Item.Client) then
               Clients (Item.Client).Box.Close;
               Dead.Append (Clients (Item.Client));
               Clients.Delete (Item.Client);
               Say ("client" & Item.Client'Image & " disconnected");
            end if;

         when Job_Done =>
            Finish (Item);

         when Progress =>
            declare
               Event : constant JSON_Value := Object ("event", "progress");
            begin
               if Item.Done.Match then
                  Set_Field (Event, "searching", True);
               else
                  Set_Field (Event, "samples", Item.Count);
                  Set_Field (Event, "segments", Item.Seg_Count);
               end if;
               Set_Field (Event, "seconds", To_JSON
                 (Float (Item.Streamed) / Float (Item.Done.Rate)));
               Notify_All (Event);
            end;
      end case;
   end Process;

   Accepting     : Acceptor;
   Web_Accepting : Acceptor;
   Item          : Input;

begin
   Accepting.Start (Listener, False, "");
   if Web_Listener /= No_Socket then
      Web_Accepting.Start (Web_Listener, True, Web_Root);
   end if;
   loop
      Inputs.Get (Item);
      Process (Item);
   end loop;
end Run;
