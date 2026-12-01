import { createPrivateKey, sign } from 'node:crypto';
import { connect } from 'node:http2';

const validUuid = value => typeof value === 'string' && /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(value);
export function validRegistration(value) {
  if (!value || typeof value.token !== 'string' || !/^[\x21-\x7e]{1,4096}$/.test(value.token)) return false;
  if (value.provider !== undefined && typeof value.provider !== 'string') return false;
  const provider = value.provider ?? 'huawei';
  if (provider === 'huawei') return value.environment === undefined;
  return provider === 'apns' && /^[a-f0-9]{64,200}$/i.test(value.token) && value.token.length % 2 === 0 && ['sandbox','production'].includes(value.environment);
}

export function apnsPayload(eventId,deviceId) {
  if (!validUuid(eventId) || !validUuid(deviceId)) throw new Error('invalid_payload');
  return {aps:{alert:{title:'Codex Pocket',body:'任务有新进展，打开查看'},sound:'default'},eventId,deviceId};
}

// Each submission is sent once. An HTTP error or lost acknowledgement is left
// unconfirmed by the gateway ledger rather than causing another notification.
export function apnsRequest(origin, headers, body) {
  return new Promise((resolve, reject) => {
    const client=connect(origin);
    let finished=false;
    const finish=(error,status)=>{
      if(finished)return;
      finished=true;clearTimeout(timer);client.destroy();
      if(error)reject(new Error('provider_delivery_unconfirmed'));else resolve(status);
    };
    const timer=setTimeout(()=>finish(true),12000);
    client.on('error',()=>finish(true));
    client.on('goaway',()=>finish(true));
    const request=client.request(headers);
    let status;
    request.on('response',headers=>{status=headers[':status'];});
    request.on('error',()=>finish(true));
    request.on('aborted',()=>finish(true));
    request.on('end',()=>finish(false,status));
    request.resume();request.end(body);
  });
}

export function apnsSender({keyId,teamId,privateKey,topic,request=apnsRequest,now=Date.now}) {
  if(!/^[A-Z0-9]{10}$/.test(keyId??'') || !/^[A-Z0-9]{10}$/.test(teamId??'') || typeof topic!=='string' || !/^[A-Za-z0-9.-]{1,255}$/.test(topic)) throw new Error('invalid_apns_configuration');
  let key;
  try {
    key=createPrivateKey(privateKey);
    if(key.asymmetricKeyType!=='ec'||key.asymmetricKeyDetails?.namedCurve!=='prime256v1')throw new Error();
  } catch {throw new Error('invalid_apns_configuration');}
  let cached;
  const authorization=()=>{
    const seconds=Math.floor(now()/1000);
    if(cached && seconds>=cached.at && seconds-cached.at<3000)return cached.value;
    const encode=value=>Buffer.from(JSON.stringify(value)).toString('base64url');
    const unsigned=`${encode({alg:'ES256',kid:keyId})}.${encode({iss:teamId,iat:seconds})}`;
    const signature=sign('sha256',Buffer.from(unsigned),{key,dsaEncoding:'ieee-p1363'}).toString('base64url');
    cached={at:seconds,value:`bearer ${unsigned}.${signature}`};
    return cached.value;
  };
  return async(token,eventId,registration)=>{
    if(!validRegistration({token,provider:'apns',environment:registration?.environment}))throw new Error('invalid_apns_registration');
    const payload=JSON.stringify(apnsPayload(eventId,registration.deviceId));
    const origin=registration.environment==='sandbox'?'https://api.sandbox.push.apple.com':'https://api.push.apple.com';
    try {
      const status=await request(origin,{':method':'POST',':path':`/3/device/${token}`,authorization:authorization(),'apns-topic':topic,'apns-push-type':'alert','apns-priority':'10','apns-expiration':String(Math.floor(now()/1000)+3600),'apns-id':eventId,'content-type':'application/json'},payload);
      if(status!==200)throw new Error();
    } catch {throw new Error('provider_delivery_unconfirmed');}
  };
}

export function providerSender({huawei,apns}) {
  return async(token,eventId,registration={})=>{
    const provider=registration.provider??'huawei';
    const send=provider==='huawei'?huawei:provider==='apns'?apns:null;
    if(!send)throw new Error('provider_unavailable');
    await send(token,eventId,registration);
  };
}
