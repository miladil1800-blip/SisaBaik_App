const express = require('express');
const http = require('http');
const path = require('path');
const cors = require('cors');

let socketIo;
try {
  socketIo = require('socket.io');
} catch (e) {
  socketIo = null;
}

const db = require('./db/database');

const app = express();
const server = http.createServer(app);

// Declare io early to avoid temporal dead zone / reference issues
let io = null;

const PORT = process.env.PORT || 3000;

// Middleware
app.use(cors());
app.use(express.json());
app.use(express.urlencoded({ extended: true }));
app.use(express.static(path.join(__dirname, 'public')));

// REST APIs
// 1. Health check
app.get('/api/health', (req, res) => {
  res.json({
    status: 'healthy',
    timestamp: new Date().toISOString(),
    version: '1.0.0',
    service: 'Ecommerce Support Realtime Chat'
  });
});

// 2. Get all sessions (for agent dashboard)
app.get('/api/sessions', (req, res) => {
  const sessions = db.getAllSessions();
  res.json({ success: true, count: sessions.length, sessions });
});

// 3. Get single session details + messages
app.get('/api/sessions/:id', (req, res) => {
  const session = db.getSession(req.params.id);
  if (!session) {
    return res.status(404).json({ success: false, error: 'Session not found' });
  }
  const messages = db.getMessagesBySession(req.params.id);
  res.json({ success: true, session, messages });
});

// 4. Create new customer chat session (REST endpoint alternative)
app.post('/api/sessions', (req, res) => {
  const { customerName, customerEmail, orderId } = req.body;
  const session = db.createSession({ customerName, customerEmail, orderId });
  // Add initial system message
  db.addMessage({
    sessionId: session.id,
    senderType: 'system',
    senderName: 'System Bot',
    content: `Welcome to customer support, ${session.customer_name}! An agent has been alerted and will join shortly.`
  });

  if (io) {
    io.to('agents_room').emit('agent:new_queue_item', session);
  }

  res.status(201).json({ success: true, session });
});

// 5. Canned responses
app.get('/api/canned-responses', (req, res) => {
  res.json({ success: true, responses: db.getCannedResponses() });
});

// Setup Socket.IO if available
if (socketIo) {
  io = socketIo(server, {
    cors: {
      origin: '*',
      methods: ['GET', 'POST']
    }
  });

  io.on('connection', (socket) => {
    // Agent joins support dashboard room
    socket.on('agent:subscribe', (agentData) => {
      socket.join('agents_room');
      socket.agentInfo = agentData || { name: 'Support Agent' };
      socket.emit('agent:subscribed_ack', {
        message: 'Connected to Agent Control Network',
        activeSessions: db.getAllSessions()
      });
    });

    // Customer initiates chat session
    socket.on('customer:start_session', (payload) => {
      const { customerName, customerEmail, orderId } = payload || {};
      const session = db.createSession({ customerName, customerEmail, orderId });

      socket.join(`session:${session.id}`);
      socket.sessionId = session.id;

      // Welcome message
      const welcomeMsg = db.addMessage({
        sessionId: session.id,
        senderType: 'system',
        senderName: 'System Bot',
        content: `Hi ${session.customer_name}! Thanks for reaching out. An agent is reviewing your inquiry.`
      });

      // Confirm to customer
      socket.emit('session:created', {
        session,
        messages: [welcomeMsg]
      });

      // Notify agents
      io.to('agents_room').emit('agent:new_queue_item', session);
    });

    // Customer or Agent rejoins an existing session room
    socket.on('session:join', ({ sessionId, role, name }) => {
      const session = db.getSession(sessionId);
      if (!session) {
        socket.emit('error', { message: 'Session not found' });
        return;
      }
      socket.join(`session:${sessionId}`);
      socket.sessionId = sessionId;
      socket.role = role || 'customer';
      socket.userName = name || 'User';

      const messages = db.getMessagesBySession(sessionId);
      socket.emit('session:history', { session, messages });
    });

    // Agent claims session
    socket.on('agent:claim_session', ({ sessionId, agentName }) => {
      const session = db.getSession(sessionId);
      if (!session) return;

      const updated = db.updateSession(sessionId, {
        status: 'active',
        assigned_agent_id: agentName || 'Agent Support'
      });

      // System notification in room
      const sysMsg = db.addMessage({
        sessionId: sessionId,
        senderType: 'system',
        senderName: 'System',
        content: `${agentName || 'Agent'} has joined the chat and is ready to assist.`
      });

      io.to(`session:${sessionId}`).emit('session:updated', { session: updated });
      io.to(`session:${sessionId}`).emit('chat:message', sysMsg);

      // Notify all agents dashboard
      io.to('agents_room').emit('agent:session_status_changed', { session: updated });
    });

    // Chat Message Exchange
    socket.on('chat:message', ({ sessionId, senderType, senderName, content }) => {
      if (!sessionId || !content || !content.trim()) return;

      const cleanContent = content.trim().slice(0, 2000); // 2000 chars security limit
      const message = db.addMessage({
        sessionId,
        senderType: senderType || 'customer',
        senderName: senderName || 'Anonymous',
        content: cleanContent
      });

      // Broadcast to specific chat room
      io.to(`session:${sessionId}`).emit('chat:message', message);

      // Notify agent dashboard to update conversation previews
      io.to('agents_room').emit('agent:message_preview_update', {
        sessionId,
        lastMessage: message
      });
    });

    // Typing Indicators
    socket.on('chat:typing', ({ sessionId, senderType, senderName, isTyping }) => {
      if (!sessionId) return;
      socket.to(`session:${sessionId}`).emit('chat:typing', {
        sessionId,
        senderType,
        senderName,
        isTyping: !!isTyping
      });
    });

    // Resolve Chat Session
    socket.on('session:resolve', ({ sessionId, resolvedBy }) => {
      const session = db.getSession(sessionId);
      if (!session) return;

      const updated = db.updateSession(sessionId, { status: 'resolved' });
      const closeMsg = db.addMessage({
        sessionId,
        senderType: 'system',
        senderName: 'System',
        content: `This chat session has been marked as resolved by ${resolvedBy || 'agent'}. Thank you for shopping with us!`
      });

      io.to(`session:${sessionId}`).emit('chat:message', closeMsg);
      io.to(`session:${sessionId}`).emit('session:resolved', { session: updated });
      io.to('agents_room').emit('agent:session_status_changed', { session: updated });
    });

    socket.on('disconnect', () => {
      // Clean disconnect
    });
  });
}

// Fallback Polling / Long-poll endpoint for environments without WebSocket support
app.get('/api/poll/messages', (req, res) => {
  const { sessionId, sinceId } = req.query;
  if (!sessionId) {
    return res.status(400).json({ error: 'Missing sessionId parameter' });
  }
  const messages = db.getMessagesBySession(sessionId);
  const filtered = sinceId ? messages.filter(m => m.id > parseInt(sinceId, 10)) : messages;
  res.json({ success: true, messages: filtered });
});

app.post('/api/poll/messages', (req, res) => {
  const { sessionId, senderType, senderName, content } = req.body;
  if (!sessionId || !content) {
    return res.status(400).json({ error: 'Missing required fields' });
  }
  const message = db.addMessage({
    sessionId,
    senderType: senderType || 'customer',
    senderName: senderName || 'Shopper',
    content: content.slice(0, 2000)
  });
  res.json({ success: true, message });
});

// Start Server
if (require.main === module) {
  server.listen(PORT, () => {
    console.log(`=======================================================`);
    console.log(`  🚀 E-Commerce Customer Support Chat Server Running   `);
    console.log(`  - Storefront with Chat: http://localhost:${PORT}/     `);
    console.log(`  - Support Agent Console: http://localhost:${PORT}/agent.html`);
    console.log(`  - REST Health Status:    http://localhost:${PORT}/api/health`);
    console.log(`=======================================================`);
  });
}

module.exports = { app, server, db };
