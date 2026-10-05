-- ***************************************************************************
--                      LogicBridge Server - Main Program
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

--  logicbridge-server: serves a Kingst logic analyzer over the protocol
--  in docs/PROTOCOL.md.
--
--    logicbridge-server [--sim] [-f FIRMWARE_DIR]
--                       [--port 5027] [--listen 127.0.0.1]
--                       [--web PORT [--web-root DIR]]

with Ada.Command_Line;       use Ada.Command_Line;
with Ada.Exceptions;         use Ada.Exceptions;
with Ada.Strings.Unbounded;  use Ada.Strings.Unbounded;
with Ada.Text_IO;            use Ada.Text_IO;
with GNAT.OS_Lib;
with GNAT.Sockets;           use GNAT.Sockets;

with Kingst;
with Server;
with Server.Session;
with Server.Web;

procedure Logicbridge_Server is

   use type Server.Session.Source_Kind;

   Usage_Error : exception;

   Kind         : Server.Session.Source_Kind := Server.Session.Hardware;
   Firmware_Dir : Unbounded_String;
   Port         : Port_Type := Server.Default_Port;
   Listen_On    : Unbounded_String := To_Unbounded_String ("127.0.0.1");
   Web_Port     : Port_Type := 0;
   Web_Root     : Unbounded_String;   --  empty: Server.Web.Default_Root

   procedure Usage is
   begin
      Put_Line ("usage: logicbridge-server [--sim] [-f FIRMWARE_DIR]");
      Put_Line ("         [--port PORT] [--listen ADDRESS]");
      Put_Line ("         [--web PORT [--web-root DIR]]");
   end Usage;

   function Listener (At_Port : Port_Type) return Socket_Type is
      S       : Socket_Type;
      Address : Sock_Addr_Type;
   begin
      Create_Socket (S);
      Set_Socket_Option (S, Socket_Level, (Reuse_Address, True));
      Address.Addr := Inet_Addr (To_String (Listen_On));
      Address.Port := At_Port;
      Bind_Socket (S, Address);
      Listen_Socket (S);
      return S;
   end Listener;

   I : Positive := 1;

   function Next return String is
   begin
      if I >= Argument_Count then
         raise Usage_Error with "missing value after " & Argument (I);
      end if;
      I := I + 1;
      return Argument (I);
   end Next;

begin
   while I <= Argument_Count loop
      declare
         Opt : constant String := Argument (I);
      begin
         if Opt = "--sim" then
            Kind := Server.Session.Simulated;
         elsif Opt = "-f" then
            Firmware_Dir := To_Unbounded_String (Next);
         elsif Opt = "--port" then
            Port := Port_Type'Value (Next);
         elsif Opt = "--listen" then
            Listen_On := To_Unbounded_String (Next);
         elsif Opt = "--web" then
            Web_Port := Port_Type'Value (Next);
         elsif Opt = "--web-root" then
            Web_Root := To_Unbounded_String (Next);
         elsif Opt = "-h" or else Opt = "--help" then
            --  Not "return": the server's tasks are waiting for work, and
            --  the program would wait for them for ever
            Usage;
            Flush;
            GNAT.OS_Lib.OS_Exit (0);
         else
            raise Usage_Error with "unknown option " & Opt;
         end if;
      end;
      I := I + 1;
   end loop;

   Server.Session.Open_Source (Kind, To_String (Firmware_Dir));

   declare
      Main : constant Socket_Type := Listener (Port);
      Web  : constant Socket_Type :=
        (if Web_Port /= 0 then Listener (Web_Port) else No_Socket);
      Root : constant String :=
        (if Length (Web_Root) > 0 then To_String (Web_Root)
         else Server.Web.Default_Root);
   begin
      Put_Line ("logicbridge-server " & Server.Version & ": "
                & (if Kind = Server.Session.Simulated then "simulated analyzer"
                   else "analyzer on USB")
                & ", listening on " & To_String (Listen_On) & ":"
                & Port_Type'Image (Port)
                & (if Web_Port /= 0 then ", web on port" & Web_Port'Image
                   else ""));
      Flush;
      Server.Session.Run (Main, Web, Root);
   end;
exception
   when E : Usage_Error =>
      Put_Line (Standard_Error, "logicbridge-server: " & Exception_Message (E));
      Usage;
      Flush;
      GNAT.OS_Lib.OS_Exit (2);
   when Constraint_Error =>
      Put_Line (Standard_Error, "logicbridge-server: a port must be a number");
      Usage;
      Flush;
      GNAT.OS_Lib.OS_Exit (2);
   when E : Kingst.Device_Error | Kingst.Firmware_Error =>
      Put_Line (Standard_Error, "logicbridge-server: " & Exception_Message (E));
      GNAT.OS_Lib.OS_Exit (1);
   when E : Socket_Error =>
      Put_Line (Standard_Error, "logicbridge-server: " & Exception_Message (E));
      GNAT.OS_Lib.OS_Exit (1);
end Logicbridge_Server;
