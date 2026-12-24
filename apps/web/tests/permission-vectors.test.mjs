import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { effectiveFieldRestrictions, intersectFieldRestrictions, PermissionService } from '../domain/identity/security.mjs';

const vectors = JSON.parse(fs.readFileSync(new URL('../../../kernel/spec/permission-vectors.json', import.meta.url), 'utf8'));
const iface = { code: 'customer.read', tenant_id: 'default', enabled: 1, fields_json: '[]' };
const user = { id: 'user-sales', role: 'member', tenantId: 'default', departmentId: 'dept-sales', active: true };
const agent = { id: 'agent-reader', name: 'reader', role: 'reader', status: 'active', tenantId: 'default', departmentId: 'dept-sales' };

test('shared permission vectors: field restrictions match Web effective field policy', () => {
  for (const vector of vectors.fieldRestrictions) {
    const decision = effectiveFieldRestrictions(...vector.sets);
    assert.equal(decision.allowed, vector.expected.allowed, vector.name);
    assert.deepEqual(decision.fields, vector.expected.fields, vector.name);
    const folded = vector.sets.reduce((result, set, index) => index === 0 ? [...new Set(set)] : intersectFieldRestrictions(result, set), []);
    assert.deepEqual(folded, vector.expected.fields, vector.name);
  }
});

test('shared permission vectors: Web subject decisions', async () => {
  for (const vector of vectors.webSubjectDecisions) {
    const rules = vector.rules.map((rule, index) => ({
      id: `vector-${index}`, tenant_id: 'default', interface_code: iface.code,
      subject_type: rule.subjectType,
      subject_id: rule.subjectType === 'user' ? user.id : rule.subjectType === 'agent' ? agent.id : 'role-vector',
      effect: rule.effect, record_scope: rule.recordScope, fields_json: JSON.stringify(rule.fields ?? []),
    }));
    const service = new PermissionService({
      interfaceByCode: async () => iface,
      permissions: async () => rules,
      departments: async () => [
        { id: 'dept-root', tenant_id: 'default', parent_id: null },
        { id: 'dept-sales', tenant_id: 'default', parent_id: 'dept-root' },
      ],
    });
    const decision = await service.baseCheck(user, iface.code, vector.withAgent ? agent : null);
    assert.equal(decision.allowed, vector.expected.allowed, vector.name);
    if ('reason' in vector.expected) assert.equal(decision.reason, vector.expected.reason, vector.name);
    if ('detail' in vector.expected) assert.equal(decision.detail, vector.expected.detail, vector.name);
    if ('scope' in vector.expected) assert.equal(decision.scope, vector.expected.scope, vector.name);
    if ('fields' in vector.expected) assert.deepEqual(decision.fields, vector.expected.fields, vector.name);
  }
});
