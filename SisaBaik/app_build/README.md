# Real-Time E-Commerce Customer Support Chat Application

Built by the Autonomous AI Developer Pipeline based on `production_artifacts/Technical_Specification.md`.

## Features
- **Storefront Embeddable Customer Chat Widget**:
  - Floating launcher with unread notification badges.
  - Pre-chat form capturing Customer Name, Email, and optional Order ID.
  - Sub-100ms real-time messaging via Socket.IO / WebSockets.
  - Live typing indicator ("Support is typing...").
  - Persistent session recovery across page navigations using LocalStorage.
- **Support Agent Console**:
  - Live multi-inquiry queue (`Queue`, `Active`, `Resolved`).
  - One-click Inquiry Claiming & Resolution.
  - E-Commerce Context Panel displaying shopper credentials and referenced Order numbers.
  - Pre-configured Canned Responses toolbar for instant shipping, return, and promo answers.
  - Audio and visual alerts on incoming customer chats.
- **Zero-Dependency Resilience**:
  - Uses file-persisted atomic JSON storage fallback matching the SQLite schema (`chat_sessions`, `messages`, `canned_responses`), allowing zero-setup immediate launch on any environment.

## Quick Start
```bash
cd app_build
npm install
npm start
```
Then navigate to:
- **E-Commerce Storefront**: `http://localhost:3000/`
- **Agent Support Console**: `http://localhost:3000/agent.html`
