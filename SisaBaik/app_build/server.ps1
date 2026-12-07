param(
    [int]$Port = $(if ($env:PORT) { [int]$env:PORT } else { 3000 }),
    [switch]$CompileOnly
)

$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Web.Extensions

$csharpCode = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

public class SupportChatServer
{
    private readonly int _port;
    private readonly string _publicDir;
    private readonly string _storeFile;
    private readonly object _dbLock = new object();
    private readonly object _clientsLock = new object();
    private readonly List<WsClient> _wsClients = new List<WsClient>();
    private readonly JavaScriptSerializer _json = new JavaScriptSerializer() { MaxJsonLength = 10485760 };
    private volatile bool _running = false;
    private readonly List<TcpListener> _listeners = new List<TcpListener>();

    public SupportChatServer(int port, string publicDir, string storeFile)
    {
        _port = port;
        _publicDir = Path.GetFullPath(publicDir);
        _storeFile = Path.GetFullPath(storeFile);
        EnsureStoreExists();
    }

    private class WsClient
    {
        public string Id = Guid.NewGuid().ToString("N");
        public TcpClient Tcp;
        public NetworkStream Stream;
        public readonly object SendLock = new object();
        public readonly HashSet<string> Rooms = new HashSet<string>();
        public string SessionId;
        public string Role;
        public string UserName;
        public volatile bool Connected = true;
    }

    private Dictionary<string, object> DefaultStore()
    {
        var canned = new List<object>
        {
            new Dictionary<string, object> { {"id", 1}, {"shortcut", "/greeting"}, {"title", "Standard Greeting"}, {"body", "Hello! Thanks for reaching out to customer support. How can I help with your order today?"} },
            new Dictionary<string, object> { {"id", 2}, {"shortcut", "/shipping"}, {"title", "Shipping Times"}, {"body", "Standard shipping takes 3-5 business days. Express shipping delivers in 1-2 business days with full tracking."} },
            new Dictionary<string, object> { {"id", 3}, {"shortcut", "/return"}, {"title", "30-Day Return Policy"}, {"body", "We offer hassle-free 30-day returns on unworn items in original packaging. Would you like me to generate a prepaid return label?"} },
            new Dictionary<string, object> { {"id", 4}, {"shortcut", "/discount"}, {"title", "Promo Discount"}, {"body", "As a thank you, you can use coupon code SUPPORT10 at checkout for 10% off your purchase!"} },
            new Dictionary<string, object> { {"id", 5}, {"shortcut", "/orderstatus"}, {"title", "Request Order Number"}, {"body", "Could you please confirm your order number (e.g. ORD-10293)? I will inspect the warehouse tracking immediately."} },
            new Dictionary<string, object> { {"id", 6}, {"shortcut", "/closing"}, {"title", "Chat Resolution"}, {"body", "It was a pleasure assisting you today! Please let us know if you need anything else. Have a fantastic day!"} }
        };
        return new Dictionary<string, object>
        {
            {"chat_sessions", new List<object>()},
            {"messages", new List<object>()},
            {"canned_responses", canned}
        };
    }

    private void EnsureStoreExists()
    {
        lock (_dbLock)
        {
            string dir = Path.GetDirectoryName(_storeFile);
            if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
            if (!File.Exists(_storeFile))
            {
                File.WriteAllText(_storeFile, _json.Serialize(DefaultStore()), Encoding.UTF8);
            }
        }
    }

    private Dictionary<string, object> LoadStore()
    {
        try
        {
            string raw = File.ReadAllText(_storeFile, Encoding.UTF8);
            if (!string.IsNullOrWhiteSpace(raw))
            {
                var parsed = _json.Deserialize<Dictionary<string, object>>(raw);
                if (parsed != null)
                {
                    if (!parsed.ContainsKey("chat_sessions")) parsed["chat_sessions"] = new List<object>();
                    if (!parsed.ContainsKey("messages")) parsed["messages"] = new List<object>();
                    if (!parsed.ContainsKey("canned_responses")) parsed["canned_responses"] = DefaultStore()["canned_responses"];
                    return parsed;
                }
            }
        }
        catch { }
        return DefaultStore();
    }

    private void SaveStore(Dictionary<string, object> store)
    {
        File.WriteAllText(_storeFile, _json.Serialize(store), Encoding.UTF8);
    }

    private static List<Dictionary<string, object>> AsList(object obj)
    {
        var list = new List<Dictionary<string, object>>();
        var enumerable = obj as System.Collections.IEnumerable;
        if (enumerable == null) return list;
        foreach (var item in enumerable)
        {
            var dict = item as Dictionary<string, object>;
            if (dict != null) list.Add(dict);
        }
        return list;
    }

    private static string GetStr(Dictionary<string, object> d, string key, string fallback = "")
    {
        if (d != null && d.ContainsKey(key) && d[key] != null) return Convert.ToString(d[key]);
        return fallback;
    }

    private Dictionary<string, object> CreateSession(string name, string email, string orderId, out Dictionary<string, object> welcomeMsg)
    {
        lock (_dbLock)
        {
            var store = LoadStore();
            var sessions = AsList(store["chat_sessions"]);
            var messages = AsList(store["messages"]);

            string now = DateTime.UtcNow.ToString("o");
            string sessionId = "sess_" + DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + "_" + Guid.NewGuid().ToString("N").Substring(0, 6);
            string cleanName = string.IsNullOrWhiteSpace(name) ? "Valued Shopper" : name.Trim();

            var session = new Dictionary<string, object>
            {
                {"id", sessionId},
                {"customer_name", cleanName},
                {"customer_email", (email ?? "").Trim()},
                {"order_id", (orderId ?? "").Trim()},
                {"status", "queued"},
                {"assigned_agent_id", null},
                {"created_at", now},
                {"updated_at", now}
            };
            sessions.Add(session);

            int nextMsgId = messages.Count > 0 ? messages.Max(m => Convert.ToInt32(m["id"])) + 1 : 1;
            welcomeMsg = new Dictionary<string, object>
            {
                {"id", nextMsgId},
                {"session_id", sessionId},
                {"sender_type", "system"},
                {"sender_name", "System Bot"},
                {"content", "Hi " + cleanName + "! Thanks for reaching out. An agent is reviewing your inquiry."},
                {"timestamp", now}
            };
            messages.Add(welcomeMsg);

            store["chat_sessions"] = sessions.Cast<object>().ToList();
            store["messages"] = messages.Cast<object>().ToList();
            SaveStore(store);
            return session;
        }
    }

    private List<Dictionary<string, object>> GetAllSessionsSorted()
    {
        lock (_dbLock)
        {
            var store = LoadStore();
            var sessions = AsList(store["chat_sessions"]);
            sessions.Sort((a, b) => string.Compare(GetStr(b, "created_at"), GetStr(a, "created_at"), StringComparison.Ordinal));
            return sessions;
        }
    }

    private Dictionary<string, object> GetSessionById(string id)
    {
        lock (_dbLock)
        {
            var store = LoadStore();
            return AsList(store["chat_sessions"]).FirstOrDefault(s => GetStr(s, "id") == id);
        }
    }

    private List<Dictionary<string, object>> GetMessagesBySession(string id, int sinceId = 0)
    {
        lock (_dbLock)
        {
            var store = LoadStore();
            return AsList(store["messages"])
                .Where(m => GetStr(m, "session_id") == id && Convert.ToInt32(m["id"]) > sinceId)
                .ToList();
        }
    }

    private Dictionary<string, object> UpdateSession(string id, Dictionary<string, object> updates)
    {
        lock (_dbLock)
        {
            var store = LoadStore();
            var sessions = AsList(store["chat_sessions"]);
            var session = sessions.FirstOrDefault(s => GetStr(s, "id") == id);
            if (session == null) return null;
            foreach (var kv in updates) session[kv.Key] = kv.Value;
            session["updated_at"] = DateTime.UtcNow.ToString("o");
            store["chat_sessions"] = sessions.Cast<object>().ToList();
            SaveStore(store);
            return session;
        }
    }

    private Dictionary<string, object> AddMessage(string sessionId, string senderType, string senderName, string content)
    {
        lock (_dbLock)
        {
            var store = LoadStore();
            var sessions = AsList(store["chat_sessions"]);
            var messages = AsList(store["messages"]);
            string now = DateTime.UtcNow.ToString("o");
            int nextMsgId = messages.Count > 0 ? messages.Max(m => Convert.ToInt32(m["id"])) + 1 : 1;

            string clean = (content ?? "").Trim();
            if (clean.Length > 2000) clean = clean.Substring(0, 2000);

            var msg = new Dictionary<string, object>
            {
                {"id", nextMsgId},
                {"session_id", sessionId},
                {"sender_type", string.IsNullOrWhiteSpace(senderType) ? "customer" : senderType},
                {"sender_name", string.IsNullOrWhiteSpace(senderName) ? "Anonymous" : senderName},
                {"content", clean},
                {"timestamp", now}
            };
            messages.Add(msg);

            var session = sessions.FirstOrDefault(s => GetStr(s, "id") == sessionId);
            if (session != null)
            {
                session["updated_at"] = now;
                session["last_message"] = clean;
            }

            store["chat_sessions"] = sessions.Cast<object>().ToList();
            store["messages"] = messages.Cast<object>().ToList();
            SaveStore(store);
            return msg;
        }
    }

    public void Start()
    {
        StartAsync();
        while (_running)
        {
            Thread.Sleep(500);
        }
    }

    public void StartAsync()
    {
        _running = true;
        TryStartListener(IPAddress.Loopback);
        TryStartListener(IPAddress.IPv6Loopback);

        if (_listeners.Count == 0)
        {
            throw new InvalidOperationException("Could not bind to port " + _port);
        }

        Console.WriteLine("=======================================================");
        Console.WriteLine("  E-Commerce Customer Support Chat Server Running");
        Console.WriteLine("  - Storefront with Chat:   http://localhost:" + _port + "/");
        Console.WriteLine("  - Support Agent Console:  http://localhost:" + _port + "/agent.html");
        Console.WriteLine("  - REST Health Status:     http://localhost:" + _port + "/api/health");
        Console.WriteLine("=======================================================");
    }

    public void Stop()
    {
        _running = false;
        foreach (var l in _listeners)
        {
            try { l.Stop(); } catch { }
        }
        _listeners.Clear();
    }

    private void TryStartListener(IPAddress addr)
    {
        try
        {
            var listener = new TcpListener(addr, _port);
            listener.Start();
            _listeners.Add(listener);
            var t = new Thread(() => AcceptLoop(listener)) { IsBackground = true };
            t.Start();
        }
        catch { }
    }

    private void AcceptLoop(TcpListener listener)
    {
        while (_running)
        {
            try
            {
                var client = listener.AcceptTcpClient();
                ThreadPool.QueueUserWorkItem(_ => HandleClient(client));
            }
            catch
            {
                if (!_running) break;
            }
        }
    }

    private void HandleClient(TcpClient tcp)
    {
        try
        {
            tcp.NoDelay = true;
            var stream = tcp.GetStream();
            var req = ReadHttpRequest(stream);
            if (req == null)
            {
                tcp.Close();
                return;
            }

            string upgrade;
            if (req.Headers.TryGetValue("upgrade", out upgrade) && upgrade.Equals("websocket", StringComparison.OrdinalIgnoreCase))
            {
                HandleWebSocket(tcp, stream, req);
                return;
            }

            HandleHttp(stream, req);
            tcp.Close();
        }
        catch
        {
            try { tcp.Close(); } catch { }
        }
    }

    private class HttpReq
    {
        public string Method;
        public string RawUrl;
        public string Path;
        public Dictionary<string, string> Query = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public Dictionary<string, string> Headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public byte[] Body = new byte[0];
    }

    private HttpReq ReadHttpRequest(NetworkStream stream)
    {
        var buf = new MemoryStream();
        var temp = new byte[4096];
        int headerEnd = -1;

        while (headerEnd < 0)
        {
            int read = stream.Read(temp, 0, temp.Length);
            if (read <= 0) return null;
            buf.Write(temp, 0, read);
            byte[] current = buf.ToArray();
            headerEnd = IndexOfBytes(current, new byte[] { 13, 10, 13, 10 });
            if (buf.Length > 65536) return null;
        }

        byte[] all = buf.ToArray();
        string headerText = Encoding.ASCII.GetString(all, 0, headerEnd);
        string[] lines = headerText.Split(new[] { "\r\n" }, StringSplitOptions.None);
        if (lines.Length == 0) return null;

        string[] first = lines[0].Split(' ');
        if (first.Length < 2) return null;

        var req = new HttpReq
        {
            Method = first[0].ToUpperInvariant(),
            RawUrl = first[1]
        };

        int qIdx = req.RawUrl.IndexOf('?');
        if (qIdx >= 0)
        {
            req.Path = Uri.UnescapeDataString(req.RawUrl.Substring(0, qIdx));
            string qs = req.RawUrl.Substring(qIdx + 1);
            foreach (string pair in qs.Split('&'))
            {
                if (string.IsNullOrEmpty(pair)) continue;
                int eq = pair.IndexOf('=');
                if (eq >= 0)
                    req.Query[Uri.UnescapeDataString(pair.Substring(0, eq))] = Uri.UnescapeDataString(pair.Substring(eq + 1));
                else
                    req.Query[Uri.UnescapeDataString(pair)] = "";
            }
        }
        else
        {
            req.Path = Uri.UnescapeDataString(req.RawUrl);
        }

        for (int i = 1; i < lines.Length; i++)
        {
            int colon = lines[i].IndexOf(':');
            if (colon > 0)
            {
                string k = lines[i].Substring(0, colon).Trim();
                string v = lines[i].Substring(colon + 1).Trim();
                req.Headers[k] = v;
            }
        }

        int bodyStart = headerEnd + 4;
        int alreadyReadBody = all.Length - bodyStart;
        int contentLen = 0;
        string clVal;
        if (req.Headers.TryGetValue("content-length", out clVal)) int.TryParse(clVal, out contentLen);

        if (contentLen > 0)
        {
            var bodyStream = new MemoryStream();
            if (alreadyReadBody > 0) bodyStream.Write(all, bodyStart, Math.Min(alreadyReadBody, contentLen));
            while (bodyStream.Length < contentLen)
            {
                int need = Math.Min(temp.Length, contentLen - (int)bodyStream.Length);
                int r = stream.Read(temp, 0, need);
                if (r <= 0) break;
                bodyStream.Write(temp, 0, r);
            }
            req.Body = bodyStream.ToArray();
        }

        return req;
    }

    private static int IndexOfBytes(byte[] haystack, byte[] needle)
    {
        for (int i = 0; i <= haystack.Length - needle.Length; i++)
        {
            bool match = true;
            for (int j = 0; j < needle.Length; j++)
            {
                if (haystack[i + j] != needle[j]) { match = false; break; }
            }
            if (match) return i;
        }
        return -1;
    }

    private void HandleHttp(NetworkStream stream, HttpReq req)
    {
        if (req.Method == "OPTIONS")
        {
            SendResponse(stream, 200, "OK", "text/plain", new byte[0]);
            return;
        }

        if (req.Path == "/socket.io/socket.io.js")
        {
            SendResponse(stream, 200, "OK", "application/javascript; charset=utf-8", Encoding.UTF8.GetBytes(GetSocketShimJs()));
            return;
        }

        if (req.Method == "GET" && req.Path == "/api/health")
        {
            SendJson(stream, 200, new Dictionary<string, object>
            {
                {"status", "healthy"},
                {"timestamp", DateTime.UtcNow.ToString("o")},
                {"version", "1.0.0"},
                {"service", "Ecommerce Support Realtime Chat"}
            });
            return;
        }

        if (req.Method == "GET" && req.Path == "/api/sessions")
        {
            var sessions = GetAllSessionsSorted();
            SendJson(stream, 200, new Dictionary<string, object>
            {
                {"success", true},
                {"count", sessions.Count},
                {"sessions", sessions}
            });
            return;
        }

        if (req.Method == "GET" && req.Path.StartsWith("/api/sessions/"))
        {
            string id = req.Path.Substring("/api/sessions/".Length).Trim();
            var session = GetSessionById(id);
            if (session == null)
            {
                SendJson(stream, 404, new Dictionary<string, object> { {"success", false}, {"error", "Session not found"} });
                return;
            }
            var msgs = GetMessagesBySession(id);
            SendJson(stream, 200, new Dictionary<string, object>
            {
                {"success", true},
                {"session", session},
                {"messages", msgs}
            });
            return;
        }

        if (req.Method == "POST" && req.Path == "/api/sessions")
        {
            var data = ParseJsonBody(req.Body);
            Dictionary<string, object> welcome;
            var session = CreateSession(GetStr(data, "customerName"), GetStr(data, "customerEmail"), GetStr(data, "orderId"), out welcome);
            BroadcastToRoom("agents_room", "agent:new_queue_item", session);
            SendJson(stream, 201, new Dictionary<string, object> { {"success", true}, {"session", session} });
            return;
        }

        if (req.Method == "GET" && req.Path == "/api/canned-responses")
        {
            lock (_dbLock)
            {
                var store = LoadStore();
                SendJson(stream, 200, new Dictionary<string, object> { {"success", true}, {"responses", store["canned_responses"]} });
            }
            return;
        }

        if (req.Method == "GET" && req.Path == "/api/poll/messages")
        {
            string sessionId;
            if (!req.Query.TryGetValue("sessionId", out sessionId) || string.IsNullOrEmpty(sessionId))
            {
                SendJson(stream, 400, new Dictionary<string, object> { {"error", "Missing sessionId parameter"} });
                return;
            }
            int sinceId = 0;
            string sVal;
            if (req.Query.TryGetValue("sinceId", out sVal)) int.TryParse(sVal, out sinceId);
            var msgs = GetMessagesBySession(sessionId, sinceId);
            SendJson(stream, 200, new Dictionary<string, object> { {"success", true}, {"messages", msgs} });
            return;
        }

        if (req.Method == "POST" && req.Path == "/api/poll/messages")
        {
            var data = ParseJsonBody(req.Body);
            string sessionId = GetStr(data, "sessionId");
            string content = GetStr(data, "content");
            if (string.IsNullOrEmpty(sessionId) || string.IsNullOrEmpty(content))
            {
                SendJson(stream, 400, new Dictionary<string, object> { {"error", "Missing required fields"} });
                return;
            }
            var msg = AddMessage(sessionId, GetStr(data, "senderType", "customer"), GetStr(data, "senderName", "Shopper"), content);
            BroadcastToRoom("session:" + sessionId, "chat:message", msg);
            BroadcastToRoom("agents_room", "agent:message_preview_update", new Dictionary<string, object> { {"sessionId", sessionId}, {"lastMessage", msg} });
            SendJson(stream, 200, new Dictionary<string, object> { {"success", true}, {"message", msg} });
            return;
        }

        // Static file serving
        string rel = req.Path == "/" ? "index.html" : req.Path.TrimStart('/').Replace('/', Path.DirectorySeparatorChar);
        string fullPath = Path.GetFullPath(Path.Combine(_publicDir, rel));
        if (!fullPath.StartsWith(_publicDir, StringComparison.OrdinalIgnoreCase) || !File.Exists(fullPath))
        {
            SendResponse(stream, 404, "Not Found", "text/plain", Encoding.UTF8.GetBytes("404 Not Found"));
            return;
        }

        byte[] fileBytes = File.ReadAllBytes(fullPath);
        SendResponse(stream, 200, "OK", GetMimeType(fullPath), fileBytes);
    }

    private Dictionary<string, object> ParseJsonBody(byte[] body)
    {
        try
        {
            string s = Encoding.UTF8.GetString(body ?? new byte[0]);
            if (!string.IsNullOrWhiteSpace(s))
                return _json.Deserialize<Dictionary<string, object>>(s) ?? new Dictionary<string, object>();
        }
        catch { }
        return new Dictionary<string, object>();
    }

    private void SendJson(NetworkStream stream, int code, object obj)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(_json.Serialize(obj));
        SendResponse(stream, code, code == 201 ? "Created" : (code == 404 ? "Not Found" : (code == 400 ? "Bad Request" : "OK")), "application/json; charset=utf-8", bytes);
    }

    private void SendResponse(NetworkStream stream, int code, string reason, string contentType, byte[] body)
    {
        var sb = new StringBuilder();
        sb.AppendFormat("HTTP/1.1 {0} {1}\r\n", code, reason);
        sb.AppendFormat("Content-Type: {0}\r\n", contentType);
        sb.AppendFormat("Content-Length: {0}\r\n", body.Length);
        sb.Append("Access-Control-Allow-Origin: *\r\n");
        sb.Append("Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n");
        sb.Append("Access-Control-Allow-Headers: Content-Type\r\n");
        sb.Append("Cache-Control: no-cache\r\n");
        sb.Append("Connection: close\r\n\r\n");
        byte[] hdr = Encoding.ASCII.GetBytes(sb.ToString());
        stream.Write(hdr, 0, hdr.Length);
        if (body.Length > 0) stream.Write(body, 0, body.Length);
        stream.Flush();
    }

    private static string GetMimeType(string path)
    {
        switch (Path.GetExtension(path).ToLowerInvariant())
        {
            case ".html": return "text/html; charset=utf-8";
            case ".css": return "text/css; charset=utf-8";
            case ".js": return "application/javascript; charset=utf-8";
            case ".json": return "application/json; charset=utf-8";
            case ".svg": return "image/svg+xml";
            case ".png": return "image/png";
            case ".ico": return "image/x-icon";
            default: return "application/octet-stream";
        }
    }

    private void HandleWebSocket(TcpClient tcp, NetworkStream stream, HttpReq req)
    {
        string key;
        if (!req.Headers.TryGetValue("sec-websocket-key", out key))
        {
            tcp.Close();
            return;
        }

        string acceptSeed = key.Trim() + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
        byte[] hash;
        using (var sha1 = SHA1.Create())
        {
            hash = sha1.ComputeHash(Encoding.UTF8.GetBytes(acceptSeed));
        }
        string accept = Convert.ToBase64String(hash);

        string handshake = "HTTP/1.1 101 Switching Protocols\r\n" +
                           "Upgrade: websocket\r\n" +
                           "Connection: Upgrade\r\n" +
                           "Sec-WebSocket-Accept: " + accept + "\r\n\r\n";
        byte[] hBytes = Encoding.ASCII.GetBytes(handshake);
        stream.Write(hBytes, 0, hBytes.Length);
        stream.Flush();

        var client = new WsClient { Tcp = tcp, Stream = stream };
        lock (_clientsLock) { _wsClients.Add(client); }

        try
        {
            var msgBuffer = new MemoryStream();
            while (client.Connected)
            {
                int b1 = stream.ReadByte();
                if (b1 < 0) break;
                int b2 = stream.ReadByte();
                if (b2 < 0) break;

                bool fin = (b1 & 0x80) != 0;
                int opcode = b1 & 0x0F;
                bool masked = (b2 & 0x80) != 0;
                ulong payloadLen = (ulong)(b2 & 0x7F);

                if (payloadLen == 126)
                {
                    byte[] ext = ReadExact(stream, 2);
                    if (ext == null) break;
                    payloadLen = (ulong)((ext[0] << 8) | ext[1]);
                }
                else if (payloadLen == 127)
                {
                    byte[] ext = ReadExact(stream, 8);
                    if (ext == null) break;
                    payloadLen = 0;
                    for (int i = 0; i < 8; i++) payloadLen = (payloadLen << 8) | ext[i];
                }

                byte[] maskKey = masked ? ReadExact(stream, 4) : null;
                if (masked && maskKey == null) break;

                if (payloadLen > 1048576) break;
                byte[] payload = payloadLen > 0 ? ReadExact(stream, (int)payloadLen) : new byte[0];
                if (payload == null) break;

                if (masked)
                {
                    for (int i = 0; i < payload.Length; i++) payload[i] ^= maskKey[i % 4];
                }

                if (opcode == 8) // Close
                {
                    SendWsFrame(client, 8, new byte[0]);
                    break;
                }
                if (opcode == 9) // Ping
                {
                    SendWsFrame(client, 10, payload);
                    continue;
                }
                if (opcode == 10) // Pong
                {
                    continue;
                }

                if (opcode == 1 || opcode == 0)
                {
                    msgBuffer.Write(payload, 0, payload.Length);
                    if (fin)
                    {
                        string text = Encoding.UTF8.GetString(msgBuffer.ToArray());
                        msgBuffer.SetLength(0);
                        DispatchSocketEvent(client, text);
                    }
                }
            }
        }
        catch { }
        finally
        {
            client.Connected = false;
            lock (_clientsLock) { _wsClients.Remove(client); }
            try { tcp.Close(); } catch { }
        }
    }

    private static byte[] ReadExact(NetworkStream stream, int count)
    {
        byte[] buf = new byte[count];
        int offset = 0;
        while (offset < count)
        {
            int r = stream.Read(buf, offset, count - offset);
            if (r <= 0) return null;
            offset += r;
        }
        return buf;
    }

    private void SendWsFrame(WsClient client, int opcode, byte[] payload)
    {
        if (!client.Connected) return;
        lock (client.SendLock)
        {
            try
            {
                var frame = new MemoryStream();
                frame.WriteByte((byte)(0x80 | opcode));
                if (payload.Length < 126)
                {
                    frame.WriteByte((byte)payload.Length);
                }
                else if (payload.Length <= 65535)
                {
                    frame.WriteByte(126);
                    frame.WriteByte((byte)((payload.Length >> 8) & 0xFF));
                    frame.WriteByte((byte)(payload.Length & 0xFF));
                }
                else
                {
                    frame.WriteByte(127);
                    ulong len = (ulong)payload.Length;
                    for (int i = 7; i >= 0; i--) frame.WriteByte((byte)((len >> (i * 8)) & 0xFF));
                }
                if (payload.Length > 0) frame.Write(payload, 0, payload.Length);
                byte[] bytes = frame.ToArray();
                client.Stream.Write(bytes, 0, bytes.Length);
                client.Stream.Flush();
            }
            catch
            {
                client.Connected = false;
            }
        }
    }

    private void EmitToClient(WsClient client, string eventName, object data)
    {
        string json = _json.Serialize(new Dictionary<string, object> { {"event", eventName}, {"data", data} });
        SendWsFrame(client, 1, Encoding.UTF8.GetBytes(json));
    }

    private void BroadcastToRoom(string room, string eventName, object data, WsClient exclude = null)
    {
        List<WsClient> targets;
        lock (_clientsLock)
        {
            targets = _wsClients.Where(c => c.Connected && c != exclude && c.Rooms.Contains(room)).ToList();
        }
        foreach (var t in targets) EmitToClient(t, eventName, data);
    }

    private void DispatchSocketEvent(WsClient client, string rawJson)
    {
        Dictionary<string, object> msg;
        try { msg = _json.Deserialize<Dictionary<string, object>>(rawJson); }
        catch { return; }
        if (msg == null) return;

        string ev = GetStr(msg, "event");
        var data = (msg.ContainsKey("data") ? msg["data"] as Dictionary<string, object> : null) ?? new Dictionary<string, object>();

        switch (ev)
        {
            case "agent:subscribe":
                lock (_clientsLock) { client.Rooms.Add("agents_room"); }
                EmitToClient(client, "agent:subscribed_ack", new Dictionary<string, object>
                {
                    {"message", "Connected to Agent Control Network"},
                    {"activeSessions", GetAllSessionsSorted()}
                });
                break;

            case "customer:start_session":
                Dictionary<string, object> welcome;
                var created = CreateSession(GetStr(data, "customerName"), GetStr(data, "customerEmail"), GetStr(data, "orderId"), out welcome);
                string createdId = GetStr(created, "id");
                lock (_clientsLock) { client.Rooms.Add("session:" + createdId); }
                client.SessionId = createdId;
                EmitToClient(client, "session:created", new Dictionary<string, object>
                {
                    {"session", created},
                    {"messages", new List<object> { welcome }}
                });
                BroadcastToRoom("agents_room", "agent:new_queue_item", created);
                break;

            case "session:join":
                string joinId = GetStr(data, "sessionId");
                var existing = GetSessionById(joinId);
                if (existing == null)
                {
                    EmitToClient(client, "error", new Dictionary<string, object> { {"message", "Session not found"} });
                    return;
                }
                lock (_clientsLock) { client.Rooms.Add("session:" + joinId); }
                client.SessionId = joinId;
                client.Role = GetStr(data, "role", "customer");
                client.UserName = GetStr(data, "name", "User");
                EmitToClient(client, "session:history", new Dictionary<string, object>
                {
                    {"session", existing},
                    {"messages", GetMessagesBySession(joinId)}
                });
                break;

            case "agent:claim_session":
                string claimId = GetStr(data, "sessionId");
                string agentName = GetStr(data, "agentName", "Agent Support");
                var claimed = UpdateSession(claimId, new Dictionary<string, object>
                {
                    {"status", "active"},
                    {"assigned_agent_id", agentName}
                });
                if (claimed == null) return;
                var sysMsg = AddMessage(claimId, "system", "System", agentName + " has joined the chat and is ready to assist.");
                BroadcastToRoom("session:" + claimId, "session:updated", new Dictionary<string, object> { {"session", claimed} });
                BroadcastToRoom("session:" + claimId, "chat:message", sysMsg);
                BroadcastToRoom("agents_room", "agent:session_status_changed", new Dictionary<string, object> { {"session", claimed} });
                break;

            case "chat:message":
                string msgSessionId = GetStr(data, "sessionId");
                string content = GetStr(data, "content").Trim();
                if (string.IsNullOrEmpty(msgSessionId) || string.IsNullOrEmpty(content)) return;
                var savedMsg = AddMessage(msgSessionId, GetStr(data, "senderType", "customer"), GetStr(data, "senderName", "Anonymous"), content);
                BroadcastToRoom("session:" + msgSessionId, "chat:message", savedMsg);
                BroadcastToRoom("agents_room", "agent:message_preview_update", new Dictionary<string, object>
                {
                    {"sessionId", msgSessionId},
                    {"lastMessage", savedMsg}
                });
                break;

            case "chat:typing":
                string typSessionId = GetStr(data, "sessionId");
                if (string.IsNullOrEmpty(typSessionId)) return;
                bool isTyping = data.ContainsKey("isTyping") && Convert.ToBoolean(data["isTyping"]);
                BroadcastToRoom("session:" + typSessionId, "chat:typing", new Dictionary<string, object>
                {
                    {"sessionId", typSessionId},
                    {"senderType", GetStr(data, "senderType")},
                    {"senderName", GetStr(data, "senderName")},
                    {"isTyping", isTyping}
                }, client);
                break;

            case "session:resolve":
                string resId = GetStr(data, "sessionId");
                string resolvedBy = GetStr(data, "resolvedBy", "agent");
                var resolved = UpdateSession(resId, new Dictionary<string, object> { {"status", "resolved"} });
                if (resolved == null) return;
                var closeMsg = AddMessage(resId, "system", "System", "This chat session has been marked as resolved by " + resolvedBy + ". Thank you for shopping with us!");
                BroadcastToRoom("session:" + resId, "chat:message", closeMsg);
                BroadcastToRoom("session:" + resId, "session:resolved", new Dictionary<string, object> { {"session", resolved} });
                BroadcastToRoom("agents_room", "agent:session_status_changed", new Dictionary<string, object> { {"session", resolved} });
                break;
        }
    }

    private static string GetSocketShimJs()
    {
        return @"(function(global){
  function io() {
    var handlers = {};
    var queue = [];
    var ws = null;
    var socket = {
      connected: false,
      on: function(ev, cb) {
        if (!handlers[ev]) handlers[ev] = [];
        handlers[ev].push(cb);
        return socket;
      },
      emit: function(ev, data) {
        var payload = JSON.stringify({ event: ev, data: data || {} });
        if (ws && ws.readyState === WebSocket.OPEN) {
          ws.send(payload);
        } else {
          queue.push(payload);
        }
        return socket;
      }
    };
    function trigger(ev, arg) {
      var list = handlers[ev] || [];
      for (var i = 0; i < list.length; i++) {
        try { list[i](arg); } catch (e) { console.error(e); }
      }
    }
    function connect() {
      var proto = location.protocol === 'https:' ? 'wss://' : 'ws://';
      ws = new WebSocket(proto + location.host + '/ws');
      ws.onopen = function() {
        socket.connected = true;
        while (queue.length > 0) ws.send(queue.shift());
        trigger('connect');
      };
      ws.onmessage = function(e) {
        try {
          var msg = JSON.parse(e.data);
          if (msg && msg.event) trigger(msg.event, msg.data);
        } catch (err) {}
      };
      ws.onclose = function() {
        socket.connected = false;
        trigger('disconnect');
        setTimeout(connect, 1500);
      };
    }
    connect();
    return socket;
  }
  global.io = io;
})(window);";
    }
}
'@

Add-Type -TypeDefinition $csharpCode -ReferencedAssemblies System.Web.Extensions

$baseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$publicDir = Join-Path $baseDir "public"
$storeFile = Join-Path $baseDir "db\store.json"

$server = New-Object SupportChatServer($Port, $publicDir, $storeFile)
if (-not $CompileOnly) {
    $server.Start()
}
