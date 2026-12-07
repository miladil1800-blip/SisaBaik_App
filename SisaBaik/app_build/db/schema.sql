-- E-Commerce Customer Support Chat Schema

CREATE TABLE IF NOT EXISTS chat_sessions (
    id TEXT PRIMARY KEY,
    customer_name TEXT NOT NULL,
    customer_email TEXT,
    order_id TEXT,
    status TEXT NOT NULL DEFAULT 'queued', -- queued, active, resolved
    assigned_agent_id TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS messages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id TEXT NOT NULL,
    sender_type TEXT NOT NULL, -- customer, agent, system
    sender_name TEXT NOT NULL,
    content TEXT NOT NULL,
    timestamp TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (session_id) REFERENCES chat_sessions(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS canned_responses (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    shortcut TEXT UNIQUE NOT NULL,
    title TEXT NOT NULL,
    body TEXT NOT NULL
);

-- Seed initial Canned Responses
INSERT OR IGNORE INTO canned_responses (shortcut, title, body) VALUES
('/greeting', 'Standard Greeting', 'Hello! Thanks for reaching out to customer support. How can I help with your order today?'),
('/shipping', 'Shipping Times', 'Standard shipping takes 3-5 business days. Express shipping delivers in 1-2 business days with full tracking.'),
('/return', '30-Day Return Policy', 'We offer hassle-free 30-day returns on unworn items in original packaging. Would you like me to generate a prepaid return label?'),
('/discount', 'Promo Discount', 'As a thank you, you can use coupon code SUPPORT10 at checkout for 10% off your purchase!'),
('/orderstatus', 'Request Order Number', 'Could you please confirm your order number (e.g. ORD-10293)? I will inspect the warehouse tracking immediately.'),
('/closing', 'Chat Resolution', 'It was a pleasure assisting you today! Please let us know if you need anything else. Have a fantastic day!');
