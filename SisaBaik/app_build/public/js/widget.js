/**
 * Customer Support Real-Time Chat Widget Client
 */
(function() {
  let socket = null;
  let currentSession = null;
  let pollInterval = null;
  let typingTimer = null;
  let isTyping = false;

  const elements = {
    launcherBtn: document.getElementById('chat-launcher-btn'),
    launcherBadge: document.getElementById('chat-launcher-badge'),
    container: document.getElementById('chat-widget-container'),
    closeBtn: document.getElementById('chat-close-btn'),
    preChatView: document.getElementById('pre-chat-view'),
    activeChatView: document.getElementById('active-chat-view'),
    preChatForm: document.getElementById('pre-chat-form'),
    messagesList: document.getElementById('chat-messages'),
    chatInput: document.getElementById('chat-input'),
    sendBtn: document.getElementById('chat-send-btn'),
    typingIndicator: document.getElementById('typing-indicator'),
    agentStatusText: document.getElementById('header-agent-status')
  };

  // 1. Initialize Socket.IO connection
  function initSocket() {
    if (typeof io !== 'undefined') {
      socket = io();

      socket.on('connect', () => {
        console.log('[ChatWidget] Connected to real-time server');
        // Check for existing session in localStorage
        const savedSessionId = localStorage.getItem('apex_chat_session_id');
        const savedCustomerName = localStorage.getItem('apex_chat_customer_name') || 'Customer';
        if (savedSessionId) {
          socket.emit('session:join', {
            sessionId: savedSessionId,
            role: 'customer',
            name: savedCustomerName
          });
        }
      });

      socket.on('session:created', (data) => {
        currentSession = data.session;
        localStorage.setItem('apex_chat_session_id', currentSession.id);
        localStorage.setItem('apex_chat_customer_name', currentSession.customer_name);
        showActiveChatView();
        renderMessages(data.messages || []);
      });

      socket.on('session:history', (data) => {
        if (data.session) {
          currentSession = data.session;
          showActiveChatView();
          renderMessages(data.messages || []);
          if (currentSession.assigned_agent_id) {
            elements.agentStatusText.textContent = `${currentSession.assigned_agent_id} active`;
          }
          if (currentSession.status === 'resolved') {
            elements.agentStatusText.textContent = 'Chat Resolved';
            elements.chatInput.disabled = true;
            elements.chatInput.placeholder = 'Chat session ended.';
            elements.sendBtn.disabled = true;
          }
        }
      });

      socket.on('error', (err) => {
        if (err && err.message === 'Session not found') {
          localStorage.removeItem('apex_chat_session_id');
          localStorage.removeItem('apex_chat_customer_name');
          currentSession = null;
          elements.preChatView.style.display = 'flex';
          elements.activeChatView.style.display = 'none';
        }
      });

      socket.on('session:updated', (data) => {
        if (data.session) {
          currentSession = data.session;
          if (currentSession.assigned_agent_id) {
            elements.agentStatusText.textContent = `${currentSession.assigned_agent_id} active`;
          }
        }
      });

      socket.on('chat:message', (message) => {
        appendMessage(message);
        if (elements.container.classList.contains('hidden')) {
          showNotificationBadge();
        }
      });

      socket.on('chat:typing', (data) => {
        if (data.senderType === 'agent' && data.isTyping) {
          elements.typingIndicator.style.display = 'flex';
          elements.messagesList.scrollTop = elements.messagesList.scrollHeight;
        } else {
          elements.typingIndicator.style.display = 'none';
        }
      });

      socket.on('session:resolved', () => {
        elements.agentStatusText.textContent = 'Resolved';
        elements.chatInput.disabled = true;
        elements.chatInput.placeholder = 'Chat session ended.';
        elements.sendBtn.disabled = true;
      });
    } else {
      console.warn('[ChatWidget] Socket.IO not loaded, running in HTTP polling mode');
      initPollingMode();
    }
  }

  // 2. HTTP Polling Fallback
  function initPollingMode() {
    const savedSessionId = localStorage.getItem('apex_chat_session_id');
    if (savedSessionId) {
      currentSession = { id: savedSessionId };
      showActiveChatView();
      startPolling(savedSessionId);
    }
  }

  function startPolling(sessionId) {
    if (pollInterval) clearInterval(pollInterval);
    let lastId = 0;
    pollInterval = setInterval(async () => {
      try {
        const res = await fetch(`/api/poll/messages?sessionId=${sessionId}&sinceId=${lastId}`);
        const data = await res.json();
        if (data.success && data.messages.length > 0) {
          data.messages.forEach(msg => {
            appendMessage(msg);
            if (msg.id > lastId) lastId = msg.id;
          });
        }
      } catch (e) {
        console.error('Polling error:', e);
      }
    }, 2000);
  }

  // 3. UI Actions
  function toggleWidget() {
    const isHidden = elements.container.classList.contains('hidden');
    if (isHidden) {
      elements.container.classList.remove('hidden');
      clearNotificationBadge();
      elements.chatInput.focus();
    } else {
      elements.container.classList.add('hidden');
    }
  }

  function showNotificationBadge() {
    let count = parseInt(elements.launcherBadge.textContent || '0', 10);
    count++;
    elements.launcherBadge.textContent = count;
    elements.launcherBadge.style.display = 'flex';
  }

  function clearNotificationBadge() {
    elements.launcherBadge.textContent = '0';
    elements.launcherBadge.style.display = 'none';
  }

  function showActiveChatView() {
    elements.preChatView.style.display = 'none';
    elements.activeChatView.style.display = 'flex';
  }

  function renderMessages(messages) {
    elements.messagesList.innerHTML = '';
    messages.forEach(appendMessage);
  }

  function appendMessage(msg) {
    // Avoid duplicates if re-rendered
    if (document.getElementById(`msg-${msg.id}`)) return;

    const item = document.createElement('div');
    item.id = `msg-${msg.id || Date.now()}`;
    item.className = `message-item ${msg.sender_type}`;

    const bubble = document.createElement('div');
    bubble.className = 'message-bubble';
    bubble.textContent = msg.content;

    const meta = document.createElement('div');
    meta.className = 'message-meta';
    const time = new Date(msg.timestamp || Date.now()).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
    meta.textContent = `${msg.sender_name} • ${time}`;

    item.appendChild(bubble);
    item.appendChild(meta);
    elements.messagesList.appendChild(item);

    elements.messagesList.scrollTop = elements.messagesList.scrollHeight;
  }

  // 4. Send Message Handler
  function sendMessage() {
    const text = elements.chatInput.value.trim();
    if (!text || !currentSession) return;

    const payload = {
      sessionId: currentSession.id,
      senderType: 'customer',
      senderName: currentSession.customer_name || 'Customer',
      content: text
    };

    if (socket && socket.connected) {
      socket.emit('chat:message', payload);
    } else {
      // Fallback POST
      fetch('/api/poll/messages', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload)
      }).then(r => r.json()).then(data => {
        if (data.success) appendMessage(data.message);
      });
    }

    elements.chatInput.value = '';
    notifyTyping(false);
  }

  function notifyTyping(isTypingState) {
    if (!socket || !currentSession) return;
    socket.emit('chat:typing', {
      sessionId: currentSession.id,
      senderType: 'customer',
      senderName: currentSession.customer_name,
      isTyping: isTypingState
    });
  }

  // 5. Setup Listeners
  elements.launcherBtn.addEventListener('click', toggleWidget);
  elements.closeBtn.addEventListener('click', toggleWidget);

  elements.preChatForm.addEventListener('submit', (e) => {
    e.preventDefault();
    const name = document.getElementById('pre-name').value.trim();
    const email = document.getElementById('pre-email').value.trim();
    const orderId = document.getElementById('pre-order').value.trim();

    if (!name) return;

    if (socket && socket.connected) {
      socket.emit('customer:start_session', {
        customerName: name,
        customerEmail: email,
        orderId: orderId
      });
    } else {
      // REST initiation
      fetch('/api/sessions', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ customerName: name, customerEmail: email, orderId })
      }).then(r => r.json()).then(res => {
        if (res.success) {
          currentSession = res.session;
          localStorage.setItem('apex_chat_session_id', currentSession.id);
          localStorage.setItem('apex_chat_customer_name', currentSession.customer_name);
          showActiveChatView();
          startPolling(currentSession.id);
        }
      });
    }
  });

  elements.sendBtn.addEventListener('click', sendMessage);

  elements.chatInput.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      sendMessage();
    } else {
      if (!isTyping) {
        isTyping = true;
        notifyTyping(true);
      }
      clearTimeout(typingTimer);
      typingTimer = setTimeout(() => {
        isTyping = false;
        notifyTyping(false);
      }, 1000);
    }
  });

  // Boot
  initSocket();
})();
