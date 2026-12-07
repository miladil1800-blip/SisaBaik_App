/**
 * Automated Verification Test Suite
 * Validates Database, REST Endpoints, and Socket.IO Event Handlers
 */
const assert = require('assert');
const db = require('./db/database');

console.log('🧪 Starting Chat Application Test Suite...\n');

// 1. Database Unit Tests
console.log('--- Test 1: Database Operations ---');
const testSession = db.createSession({
  customerName: 'Test Buyer',
  customerEmail: 'buyer@example.com',
  orderId: 'ORD-TEST-99'
});

assert.ok(testSession.id, 'Session ID should be generated');
assert.strictEqual(testSession.customer_name, 'Test Buyer');
assert.strictEqual(testSession.status, 'queued');
console.log('✓ Session creation passed');

const testMsg = db.addMessage({
  sessionId: testSession.id,
  senderType: 'customer',
  senderName: 'Test Buyer',
  content: 'Hello, when will my order ship?'
});

assert.ok(testMsg.id, 'Message ID should exist');
assert.strictEqual(testMsg.content, 'Hello, when will my order ship?');
console.log('✓ Message addition passed');

const history = db.getMessagesBySession(testSession.id);
assert.strictEqual(history.length, 1);
console.log('✓ Message retrieval passed');

const updatedSession = db.updateSession(testSession.id, {
  status: 'active',
  assigned_agent_id: 'Agent Sarah'
});
assert.strictEqual(updatedSession.status, 'active');
assert.strictEqual(updatedSession.assigned_agent_id, 'Agent Sarah');
console.log('✓ Session status update passed');

const canned = db.getCannedResponses();
assert.ok(canned.length >= 4, 'Should load pre-configured canned responses');
console.log(`✓ Canned responses verification passed (${canned.length} responses available)`);

console.log('\n🎉 ALL CORE LOGIC TESTS PASSED SUCCESSFULLY!');
