/*
 * Copyright (c) 2014-2026 Bjoern Kimminich & the OWASP Juice Shop contributors.
 * SPDX-License-Identifier: MIT
 */

import { describe, it, beforeEach, afterEach, mock } from 'node:test'
import assert from 'node:assert/strict'
import { login } from '../../routes/login'
import * as models from '../../models/index'
import * as security from '../../lib/insecurity'

const PAYLOAD = "' OR 1=1--"
const injectedUser = { id: 1, email: 'admin@juice-sh.op', totpSecret: '' }

// Emulates SQLite: an interpolated tautology returns the first user; a parameterized query only matches real credentials.
async function fakeQuery (sql: string) {
  return /OR\s+1\s*=\s*1/i.test(sql) ? injectedUser : null
}

function boundValues (options: any): unknown[] {
  const params = options?.replacements ?? options?.bind ?? []
  return Array.isArray(params) ? params : Object.values(params)
}

void describe('login SQL injection hardening', () => {
  let req: any
  let res: any
  let next: any
  let queryMock: any

  beforeEach(() => {
    req = { body: { email: PAYLOAD, password: 'anything' } }
    res = { send: mock.fn(), json: mock.fn(), __: (s: string) => s }
    res.status = mock.fn(() => res)
    next = mock.fn()
    queryMock = mock.method(models.sequelize, 'query', fakeQuery as any)
  })

  afterEach(() => { mock.restoreAll() })

  const runLogin = async () => {
    login()(req, res, next)
    await new Promise(resolve => setImmediate(resolve))
    const calls = queryMock.mock.calls.filter((c: any) => /FROM\s+`?Users`?/i.test(String(c.arguments[0])))
    assert.equal(calls.length, 1, 'expected exactly one Users lookup')
    return calls[0].arguments
  }

  void it('does not interpolate the payload into the SQL string', async () => {
    const [sql] = await runLogin()
    assert.ok(!String(sql).includes(PAYLOAD), `SQL contains payload: ${sql}`)
    assert.ok(!String(sql).includes("'"), `SQL contains quoted literal: ${sql}`)
    assert.ok(!/OR\s+1\s*=\s*1/i.test(String(sql)), `SQL contains tautology: ${sql}`)
  })

  void it('passes email and hashed password as bound parameters', async () => {
    const [, options] = await runLogin()
    const values = boundValues(options)
    assert.ok(values.includes(PAYLOAD), 'email not passed via replacements/bind')
    assert.ok(values.includes(security.hash('anything')), 'hashed password not passed via replacements/bind')
  })

  void it('rejects the payload login with 401 and issues no token', async () => {
    await runLogin()
    assert.equal(res.json.mock.calls.length, 0, 'payload login returned a token')
    assert.equal(res.status.mock.calls.length, 1)
    assert.equal(res.status.mock.calls[0].arguments[0], 401)
    assert.equal(next.mock.calls.length, 0)
  })
})
