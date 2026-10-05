-- ***************************************************************************
--                      LogicBridge Server - Session Specification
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

--  The server's clients: any number at once, served in order of arrival
--  by a single loop (docs/PROTOCOL.md).  The analyzer itself belongs to
--  a worker task, so that a capture waiting for its trigger holds up
--  nothing else: clients can still look at the last capture, decode it,
--  or stop the running one.

with GNAT.Sockets;

package Server.Session is

   --  The worker's analyzer: a real one, or the simulator
   type Source_Kind is (Hardware, Simulated);

   --  Open the analyzer (unless Simulated); raises Kingst.Device_Error or
   --  Kingst.Firmware_Error if that fails
   procedure Open_Source
     (Kind         : Source_Kind;
      Firmware_Dir : String := "");

   --  Accept clients on Listener, which is listening, and serve them.
   --  Does not return.  With a Web_Listener, browsers are served there
   --  too: the files in Web_Root, and the protocol over WebSocket.
   procedure Run
     (Listener     : GNAT.Sockets.Socket_Type;
      Web_Listener : GNAT.Sockets.Socket_Type := GNAT.Sockets.No_Socket;
      Web_Root     : String := "");

end Server.Session;
