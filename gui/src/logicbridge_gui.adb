-- ***************************************************************************
--                      LogicBridge GUI - Main Program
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

--  logicbridge-gui: GtkAda front end for logicbridge-server.
--
--    logicbridge-gui [--host 127.0.0.1] [--port 5027] [--setup FILE]
--
--  Start the server first:  logicbridge-server  (or --sim)

with Ada.Command_Line;       use Ada.Command_Line;
with Ada.Exceptions;         use Ada.Exceptions;
with Ada.Strings.Unbounded;  use Ada.Strings.Unbounded;
with Ada.Text_IO;            use Ada.Text_IO;
with GNAT.Sockets;

with Gtk.Main;

with Server;
with Gui_Client;
with Main_Window;

procedure Logicbridge_Gui is
   Host : Unbounded_String := To_Unbounded_String ("127.0.0.1");
   Port : GNAT.Sockets.Port_Type := Server.Default_Port;
   Setup : Unbounded_String;
   I    : Positive := 1;
begin
   while I <= Argument_Count loop
      if Argument (I) = "--version" then
         Put_Line ("logicbridge-gui " & Server.Version);
         return;
      elsif Argument (I) = "--host" and then I < Argument_Count then
         Host := To_Unbounded_String (Argument (I + 1));
         I := I + 2;
      elsif Argument (I) = "--setup" and then I < Argument_Count then
         Setup := To_Unbounded_String (Argument (I + 1));
         I := I + 2;
      elsif Argument (I) = "--port" and then I < Argument_Count then
         Port := GNAT.Sockets.Port_Type'Value (Argument (I + 1));
         I := I + 2;
      else
         Put_Line (Standard_Error,
                   "usage: logicbridge-gui [--host HOST] [--port N] [--setup FILE]"
                   & " | --version");
         Set_Exit_Status (Failure);
         return;
      end if;
   end loop;

   Gui_Client.Connect (To_String (Host), Port);
   Gtk.Main.Init;
   Main_Window.Create (To_String (Setup));
   Gtk.Main.Main;
   Gui_Client.Disconnect;

exception
   when E : Gui_Client.Connect_Error =>
      Put_Line (Standard_Error, "logicbridge-gui: " & Exception_Message (E));
      Put_Line (Standard_Error,
                "Start the server first:  logicbridge-server  (or --sim)");
      Set_Exit_Status (Failure);
end Logicbridge_Gui;
