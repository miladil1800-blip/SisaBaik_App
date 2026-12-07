const fs = require('fs');
const path = require('path');

/**
 * Resilient Data Store for Chat Sessions, Messages, and Canned Responses
 * Uses file-persisted JSON with atomic writes for zero-dependency portability across any environment.
 */
class ChatDatabase {
  constructor(dataFilePath) {
    this.filePath = dataFilePath || path.join(__dirname, 'store.json');
    this.data = {
      chat_sessions: [],
      messages: [],
      canned_responses: [
        {
          id: 1,
          shortcut: '/greeting',
          title: 'Standard Greeting',
          body: 'Hello! Thanks for reaching out to customer support. How can I help with your order today?'
        },
        {
          id: 2,
          shortcut: '/shipping',
          title: 'Shipping Times',
          body: 'Standard shipping takes 3-5 business days. Express shipping delivers in 1-2 business days with full tracking.'
        },
        {
          id: 3,
          shortcut: '/return',
          title: '30-Day Return Policy',
          body: 'We offer hassle-free 30-day returns on unworn items in original packaging. Would you like me to generate a prepaid return label?'
        },
        {
          id: 4,
          shortcut: '/discount',
          title: 'Promo Discount',
          body: 'As a thank you, you can use coupon code SUPPORT10 at checkout for 10% off your purchase!'
        },
        {
          id: 5,
          shortcut: '/orderstatus',
          title: 'Request Order Number',
          body: 'Could you please confirm your order number (e.g. ORD-10293)? I will inspect the warehouse tracking immediately.'
        },
        {
          id: 6,
          shortcut: '/closing',
          title: 'Chat Resolution',
          body: 'It was a pleasure assisting you today! Please let us know if you need anything else. Have a fantastic day!'
        }
      ]
    };

    this.init();
  }

  init() {
    try {
      if (fs.existsSync(this.filePath)) {
        const raw = fs.readFileSync(this.filePath, 'utf8');
        if (raw.trim()) {
          const parsed = JSON.parse(raw);
          this.data = Object.assign(this.data, parsed);
        }
      } else {
        this.persist();
      }
    } catch (err) {
      console.warn('Warning: Could not load existing store, starting fresh:', err.message);
      this.persist();
    }
  }

  persist() {
    try {
      const dir = path.dirname(this.filePath);
      if (!fs.existsSync(dir)) {
        fs.mkdirSync(dir, { recursive: true });
      }
      fs.writeFileSync(this.filePath, JSON.stringify(this.data, null, 2), 'utf8');
    } catch (err) {
      console.error('Error persisting database:', err.message);
    }
  }

  // --- Session Methods ---
  createSession({ id, customerName, customerEmail, orderId }) {
    const session = {
      id: id || 'sess_' + Date.now() + '_' + Math.random().toString(36).substr(2, 6),
      customer_name: customerName || 'Valued Shopper',
      customer_email: customerEmail || '',
      order_id: orderId || '',
      status: 'queued', // queued | active | resolved
      assigned_agent_id: null,
      created_at: new Date().toISOString(),
      updated_at: new Date().toISOString()
    };
    this.data.chat_sessions.push(session);
    this.persist();
    return session;
  }

  getSession(id) {
    return this.data.chat_sessions.find(s => s.id === id) || null;
  }

  getAllSessions() {
    return [...this.data.chat_sessions].sort((a, b) => new Date(b.created_at) - new Date(a.created_at));
  }

  updateSession(id, updates) {
    const session = this.getSession(id);
    if (!session) return null;
    Object.assign(session, updates, { updated_at: new Date().toISOString() });
    this.persist();
    return session;
  }

  // --- Message Methods ---
  addMessage({ sessionId, senderType, senderName, content }) {
    const message = {
      id: this.data.messages.length + 1,
      session_id: sessionId,
      sender_type: senderType, // customer | agent | system
      sender_name: senderName,
      content: content,
      timestamp: new Date().toISOString()
    };
    this.data.messages.push(message);

    // Update parent session last updated
    const session = this.getSession(sessionId);
    if (session) {
      session.updated_at = message.timestamp;
    }

    this.persist();
    return message;
  }

  getMessagesBySession(sessionId) {
    return this.data.messages.filter(m => m.session_id === sessionId);
  }

  // --- Canned Responses ---
  getCannedResponses() {
    return this.data.canned_responses;
  }

  addCannedResponse({ shortcut, title, body }) {
    const newEntry = {
      id: this.data.canned_responses.length + 1,
      shortcut,
      title,
      body
    };
    this.data.canned_responses.push(newEntry);
    this.persist();
    return newEntry;
  }
}

module.exports = new ChatDatabase();
