import http.server
import socketserver
import json
import os
import urllib.parse
from datetime import datetime

PORT = int(os.environ.get("PORT", 3000))
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
PUBLIC_DIR = os.path.join(BASE_DIR, "public")
STORE_FILE = os.path.join(BASE_DIR, "db", "store.json")

def load_store():
    if os.path.exists(STORE_FILE):
        try:
            with open(STORE_FILE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass
    return {
        "chat_sessions": [],
        "messages": [],
        "canned_responses": [
            {"id": 1, "shortcut": "/greeting", "title": "Standard Greeting", "body": "Hello! Thanks for reaching out to customer support. How can I help with your order today?"},
            {"id": 2, "shortcut": "/shipping", "title": "Shipping Times", "body": "Standard shipping takes 3-5 business days. Express shipping delivers in 1-2 business days with full tracking."},
            {"id": 3, "shortcut": "/return", "title": "30-Day Return Policy", "body": "We offer hassle-free 30-day returns on unworn items in original packaging. Would you like me to generate a prepaid return label?"},
            {"id": 4, "shortcut": "/discount", "title": "Promo Discount", "body": "As a thank you, you can use coupon code SUPPORT10 at checkout for 10% off your purchase!"},
            {"id": 5, "shortcut": "/orderstatus", "title": "Request Order Number", "body": "Could you please confirm your order number (e.g. ORD-10293)? I will inspect the warehouse tracking immediately."},
            {"id": 6, "shortcut": "/closing", "title": "Chat Resolution", "body": "It was a pleasure assisting you today! Please let us know if you need anything else. Have a fantastic day!"}
        ]
    }

def save_store(data):
    os.makedirs(os.path.dirname(STORE_FILE), exist_ok=True)
    with open(STORE_FILE, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)

class ChatRequestHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=PUBLIC_DIR, **kwargs)

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        query = urllib.parse.parse_qs(parsed.query)

        if path == "/api/health":
            self.send_json({"status": "healthy", "service": "Python Ecommerce Support Server", "port": PORT})
        elif path == "/api/sessions":
            store = load_store()
            sessions = store.get("chat_sessions", [])
            self.send_json({"success": True, "count": len(sessions), "sessions": sessions})
        elif path.startswith("/api/sessions/"):
            session_id = path.replace("/api/sessions/", "").strip()
            store = load_store()
            session = next((s for s in store.get("chat_sessions", []) if s["id"] == session_id), None)
            if session:
                msgs = [m for m in store.get("messages", []) if m["session_id"] == session_id]
                self.send_json({"success": True, "session": session, "messages": msgs})
            else:
                self.send_json({"success": False, "error": "Not found"}, status=404)
        elif path == "/api/canned-responses":
            store = load_store()
            self.send_json({"success": True, "responses": store.get("canned_responses", [])})
        elif path == "/api/poll/messages":
            session_id = query.get("sessionId", [None])[0]
            since_id = int(query.get("sinceId", [0])[0]) if query.get("sinceId") else 0
            store = load_store()
            msgs = [m for m in store.get("messages", []) if m["session_id"] == session_id and m.get("id", 0) > since_id]
            self.send_json({"success": True, "messages": msgs})
        else:
            super().do_GET()

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        content_length = int(self.headers.get("Content-Length", 0))
        body_bytes = self.rfile.read(content_length)
        data = {}
        try:
            data = json.loads(body_bytes.decode("utf-8")) if body_bytes else {}
        except Exception:
            pass

        if path == "/api/sessions":
            name = data.get("customerName", "Valued Customer")
            email = data.get("customerEmail", "")
            order_id = data.get("orderId", "")
            session_id = f"sess_{int(datetime.now().timestamp() * 1000)}"
            now_iso = datetime.now().isoformat()
            new_session = {
                "id": session_id,
                "customer_name": name,
                "customer_email": email,
                "order_id": order_id,
                "status": "queued",
                "assigned_agent_id": None,
                "created_at": now_iso,
                "updated_at": now_iso
            }
            welcome_msg = {
                "id": 1,
                "session_id": session_id,
                "sender_type": "system",
                "sender_name": "System Bot",
                "content": f"Hi {name}! Thanks for reaching out. An agent is reviewing your inquiry.",
                "timestamp": now_iso
            }
            store = load_store()
            store["chat_sessions"].append(new_session)
            store["messages"].append(welcome_msg)
            save_store(store)
            self.send_json({"success": True, "session": new_session}, status=201)

        elif path == "/api/poll/messages":
            session_id = data.get("sessionId")
            content = data.get("content", "")
            sender_type = data.get("senderType", "customer")
            sender_name = data.get("senderName", "Customer")
            now_iso = datetime.now().isoformat()

            store = load_store()
            msg_id = len(store.get("messages", [])) + 1
            new_msg = {
                "id": msg_id,
                "session_id": session_id,
                "sender_type": sender_type,
                "sender_name": sender_name,
                "content": content,
                "timestamp": now_iso
            }
            store.setdefault("messages", []).append(new_msg)
            for s in store.get("chat_sessions", []):
                if s["id"] == session_id:
                    s["updated_at"] = now_iso
                    s["last_message"] = content
                    break
            save_store(store)
            self.send_json({"success": True, "message": new_msg})
        else:
            self.send_json({"error": "Unknown POST endpoint"}, status=404)

    def send_json(self, payload, status=200):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def end_headers(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        super().end_headers()

    def do_OPTIONS(self):
        self.send_response(200)
        self.end_headers()

if __name__ == "__main__":
    print(f"Starting server on http://localhost:{PORT}")
    with socketserver.TCPServer(("", PORT), ChatRequestHandler) as httpd:
        httpd.serve_forever()

