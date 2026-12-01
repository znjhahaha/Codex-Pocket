import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, verify } from 'node:crypto';
import { apnsSender, apnsPayload, providerSender } from './apns.mjs';

const eventId = '74701caf-44a5-4764-8e78-939210eb146c';
const token = 'a1'.repeat(32);
const deviceId = '2d80c826-16c6-4b3a-ab89-814772753aee';
const {privateKey, publicKey} = generateKeyPairSync('ec', {namedCurve:'prime256v1'});
const key = privateKey.export({format:'pem',type:'pkcs8'});

test('APNs JWT and headers bind team, key, application and environment', async () => {
  let sent;
  const send=apnsSender({keyId:'KEY1234567',teamId:'TEAM123456',privateKey:key,topic:'dev.codexpocket.ios',now:()=>1700000000000,
    request:async (origin, headers, body)=>{sent={origin,headers,body};return 200;}});
  await send(token,eventId,{environment:'sandbox',deviceId});
  assert.equal(sent.origin,'https://api.sandbox.push.apple.com');
  assert.equal(sent.headers[':path'],`/3/device/${token}`);
  assert.equal(sent.headers['apns-topic'],'dev.codexpocket.ios');
  assert.equal(sent.headers['apns-push-type'],'alert');
  const parts=sent.headers.authorization.slice(7).split('.');
  assert.deepEqual(JSON.parse(Buffer.from(parts[0],'base64url')),{alg:'ES256',kid:'KEY1234567'});
  assert.deepEqual(JSON.parse(Buffer.from(parts[1],'base64url')),{iss:'TEAM123456',iat:1700000000});
  assert(verify('sha256',Buffer.from(parts.slice(0,2).join('.')),{key:publicKey,dsaEncoding:'ieee-p1363'},Buffer.from(parts[2],'base64url')));
  assert.deepEqual(JSON.parse(sent.body),apnsPayload(eventId,deviceId));
  assert.equal(JSON.parse(sent.body).deviceId,deviceId);
  assert(!sent.body.includes(token));
});

test('APNs errors never expose token and never retry a submission', async () => {
  let calls=0;
  const send=apnsSender({keyId:'KEY1234567',teamId:'TEAM123456',privateKey:key,topic:'dev.codexpocket.ios',request:async()=>{calls++;throw new Error(token);}});
  await assert.rejects(send(token,eventId,{environment:'production',deviceId}),{message:'provider_delivery_unconfirmed'});
  assert.equal(calls,1);
  await assert.rejects(send(token,eventId,{environment:'invalid',deviceId}),{message:'invalid_apns_registration'});
  assert.equal(calls,1);
});

test('APNs payload binds the opaque pairing route and rejects a missing origin', () => {
  assert.deepEqual(Object.keys(apnsPayload(eventId,deviceId)).sort(),['aps','deviceId','eventId']);
  assert.throws(()=>apnsPayload(eventId),{message:'invalid_payload'});
  assert.throws(()=>apnsPayload(eventId,'computer name'),{message:'invalid_payload'});
});

test('legacy Huawei and APNs routes remain distinct', async () => {
  const calls=[];
  const send=providerSender({huawei:async(...args)=>calls.push(['huawei',...args]),apns:async(...args)=>calls.push(['apns',...args])});
  await send('legacy',eventId);
  await send(token,eventId,{provider:'apns',environment:'production'});
  assert.equal(calls[0][0],'huawei');
  assert.equal(calls[1][0],'apns');
  await assert.rejects(send('legacy',eventId,{provider:'unknown'}));
});
