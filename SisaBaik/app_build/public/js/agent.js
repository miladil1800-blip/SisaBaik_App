/**
 * Support Agent Management Console Client
 */
(function() {
  let socket = null;
  let activeSessionId = null;
  let currentTab = 'queue'; // queue | active | resolved
  let sessions = [];
  let cannedResponses = [];
  const currentAgentName = 'Agent Sarah';

  const elements = {
    queueTab: document.getElementById('tab-queue'),
    activeTab: document.getElementById('tab-active'),
    resolvedTab: document.getElementById('tab-resolved'),
    queueCount: document.getElementById('count-queue'),
    activeCount: document.getElementById('count-active'),
    sessionList: document.getElementById('session-list'),
    activeCustomerName: document.getElementById('active-customer-name'),
    activeSessionSubtitle: document.getElementById('active-session-subtitle'),
    claimBtn: document.getElementById('btn-claim-chat'),
    resolveBtn: document.getElementById('btn-resolve-chat'),
    messagesBox: document.getElementById('agent-messages-box'),
    cannedContainer: document.getElementById('canned-chips-container'),
    agentInput: document.getElementById('agent-message-input'),
    agentSendBtn: document.getElementById('agent-send-btn'),
    contextName: document.getElementById('context-customer-name'),
    contextEmail: document.getElementById('context-customer-email'),
    contextOrder: document.getElementById('context-customer-order'),
    contextStatus: document.getElementById('context-session-status')
  };

  // 1. Initialize Socket.IO connection
  function initSocket() {
    if (typeof io !== 'undefined') {
      socket = io();

      socket.on('connect', () => {
        console.log('[AgentConsole] Connected to live agent broker');
        socket.emit('agent:subscribe', { name: currentAgentName, role: 'support_tier_1' });
      });

      socket.on('agent:subscribed_ack', (data) => {
        sessions = data.activeSessions || [];
        renderSessionList();
      });

      socket.on('agent:new_queue_item', (newSession) => {
        // Play notification chime
        playNotificationBeep();
        sessions.unshift(newSession);
        renderSessionList();
      });

      socket.on('agent:session_status_changed', ({ session }) => {
        const idx = sessions.findIndex(s => s.id === session.id);
        if (idx !== -1) {
          sessions[idx] = session;
        } else {
          sessions.unshift(session);
        }
        renderSessionList();
        if (activeSessionId === session.id) {
          updateSessionHeader(session);
          updateContextPanel(session);
        }
      });

      socket.on('chat:message', (message) => {
        if (message.session_id === activeSessionId) {
          appendAgentMessage(message);
        }
        // Update last preview
        const target = sessions.find(s => s.id === message.session_id);
        if (target) {
          target.last_message = message.content;
          renderSessionList();
        }
      });
    }

    loadInitialData();
  }

  async function loadInitialData() {
    try {
      const [sessRes, cannedRes] = await Promise.all([
        fetch('/api/sessions').then(r => r.json()),
        fetch('/api/canned-responses').then(r => r.json())
      ]);

      if (sessRes.success) {
        sessions = sessRes.sessions;
        renderSessionList();
      }

      if (cannedRes.success) {
        cannedResponses = cannedRes.responses;
        renderCannedChips();
      }
    } catch (e) {
      console.error('Failed to load initial console data:', e);
    }
  }

  function playNotificationBeep() {
    try {
      const audioCtx = new (window.AudioContext || window.webkitAudioContext)();
      const osc = audioCtx.createOscillator();
      const gain = audioCtx.createGain();
      osc.type = 'sine';
      osc.frequency.setValueAtTime(587.33, audioCtx.currentTime); // D5
      osc.frequency.setValueAtTime(880, audioCtx.currentTime + 0.1); // A5
      gain.gain.setValueAtTime(0.1, audioCtx.currentTime);
      gain.gain.exponentialRampToValueAtTime(0.001, audioCtx.currentTime + 0.35);
      osc.connect(gain);
      gain.connect(audioCtx.destination);
      osc.start();
      osc.stop(audioCtx.currentTime + 0.35);
    } catch (e) {}
  }

  // 2. Render Tabs and Session List
  function renderSessionList() {
    const queueSessions = sessions.filter(s => s.status === 'queued');
    const activeSessions = sessions.filter(s => s.status === 'active');
    const resolvedSessions = sessions.filter(s => s.status === 'resolved');

    elements.queueCount.textContent = queueSessions.length;
    elements.activeCount.textContent = activeSessions.length;

    let displayList = [];
    if (currentTab === 'queue') displayList = queueSessions;
    else if (currentTab === 'active') displayList = activeSessions;
    else displayList = resolvedSessions;

    elements.sessionList.innerHTML = '';
    if (displayList.length === 0) {
      elements.sessionList.innerHTML = `<li style="padding: 24px; text-align: center; color: #94a3b8; font-size: 13px;">No ${currentTab} chats at this time</li>`;
      return;
    }

    displayList.forEach(session => {
      const li = document.createElement('li');
      li.className = `session-card ${session.id === activeSessionId ? 'selected' : ''}`;
      li.onclick = () => selectSession(session.id);

      const time = new Date(session.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
      li.innerHTML = `
        <div class="card-top">
          <span class="customer-name">${escapeHtml(session.customer_name)}</span>
          <span class="card-time">${time}</span>
        </div>
        ${session.order_id ? `<div class="card-order">📦 ${escapeHtml(session.order_id)}</div>` : ''}
        <div class="card-preview">${escapeHtml(session.last_message || 'Session initiated...')}</div>
      `;
      elements.sessionList.appendChild(li);
    });
  }

  // 3. Select & Load Session
  async function selectSession(sessionId) {
    activeSessionId = sessionId;
    renderSessionList();

    const session = sessions.find(s => s.id === sessionId);
    if (!session) return;

    updateSessionHeader(session);
    updateContextPanel(session);

    // Join room on socket
    if (socket) {
      socket.emit('session:join', {
        sessionId: session.id,
        role: 'agent',
        name: currentAgentName
      });
    }

    // Load full message history
    try {
      const res = await fetch(`/api/sessions/${sessionId}`);
      const data = await res.json();
      if (data.success) {
        elements.messagesBox.innerHTML = '';
        data.messages.forEach(appendAgentMessage);
      }
    } catch (e) {
      console.error('Error fetching chat messages:', e);
    }
  }

  function updateSessionHeader(session) {
    elements.activeCustomerName.textContent = session.customer_name;
    elements.activeSessionSubtitle.textContent = `Order: ${session.order_id || 'N/A'} • Status: ${session.status.toUpperCase()} ${session.assigned_agent_id ? `(${session.assigned_agent_id})` : ''}`;

    if (session.status === 'queued') {
      elements.claimBtn.style.display = 'inline-block';
      elements.resolveBtn.style.display = 'none';
    } else if (session.status === 'active') {
      elements.claimBtn.style.display = 'none';
      elements.resolveBtn.style.display = 'inline-block';
    } else {
      elements.claimBtn.style.display = 'none';
      elements.resolveBtn.style.display = 'none';
    }
  }

  function updateContextPanel(session) {
    elements.contextName.textContent = session.customer_name || 'Anonymous';
    elements.contextEmail.textContent = session.customer_email || 'Not provided';
    elements.contextOrder.textContent = session.order_id || 'None';
    elements.contextStatus.textContent = session.status.toUpperCase();
  }

  function appendAgentMessage(msg) {
    if (msg.id && document.getElementById(`agent-msg-${msg.id}`)) return;
    const bubble = document.createElement('div');
    if (msg.id) bubble.id = `agent-msg-${msg.id}`;
    bubble.className = `agent-msg-bubble ${msg.sender_type}`;
    const time = new Date(msg.timestamp).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
    bubble.innerHTML = `<strong>${escapeHtml(msg.sender_name)}</strong> [${time}]:<br>${escapeHtml(msg.content)}`;
    elements.messagesBox.appendChild(bubble);
    elements.messagesBox.scrollTop = elements.messagesBox.scrollHeight;
  }

  // 4. Send Agent Message
  function sendAgentMessage(content) {
    const text = content || elements.agentInput.value.trim();
    if (!text || !activeSessionId) return;

    const payload = {
      sessionId: activeSessionId,
      senderType: 'agent',
      senderName: currentAgentName,
      content: text
    };

    if (socket && socket.connected) {
      socket.emit('chat:message', payload);
    } else {
      fetch('/api/poll/messages', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload)
      }).then(r => r.json()).then(d => {
        if (d.success) appendAgentMessage(d.message);
      });
    }

    elements.agentInput.value = '';
  }

  // 5. Canned Responses
  function renderCannedChips() {
    elements.cannedContainer.innerHTML = '';
    cannedResponses.forEach(item => {
      const btn = document.createElement('button');
      btn.className = 'chip-btn';
      btn.textContent = `${item.shortcut} (${item.title})`;
      btn.onclick = () => {
        elements.agentInput.value = item.body;
        elements.agentInput.focus();
      };
      elements.cannedContainer.appendChild(btn);
    });
  }

  function escapeHtml(text) {
    if (!text) return '';
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }

  // 6. Action Handlers
  elements.claimBtn.addEventListener('click', () => {
    if (!activeSessionId) return;
    if (socket) {
      socket.emit('agent:claim_session', { sessionId: activeSessionId, agentName: currentAgentName });
    }
  });

  elements.resolveBtn.addEventListener('click', () => {
    if (!activeSessionId) return;
    if (confirm('Are you sure you want to resolve and close this chat session?')) {
      if (socket) {
        socket.emit('session:resolve', { sessionId: activeSessionId, resolvedBy: currentAgentName });
      }
    }
  });

  elements.agentSendBtn.addEventListener('click', () => sendAgentMessage());
  elements.agentInput.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') sendAgentMessage();
  });

  // Tab Switching
  elements.queueTab.addEventListener('click', () => {
    currentTab = 'queue';
    setActiveTab(elements.queueTab);
  });
  elements.activeTab.addEventListener('click', () => {
    currentTab = 'active';
    setActiveTab(elements.activeTab);
  });
  elements.resolvedTab.addEventListener('click', () => {
    currentTab = 'resolved';
    setActiveTab(elements.resolvedTab);
  });

  function setActiveTab(selected) {
    [elements.queueTab, elements.activeTab, elements.resolvedTab].forEach(t => t.classList.remove('active'));
    selected.classList.add('active');
    renderSessionList();
  }

  // Run
  initSocket();
})();
