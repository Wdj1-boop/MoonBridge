import test from 'node:test';import assert from 'node:assert/strict';import fs from 'node:fs';import os from 'node:os';import path from 'node:path';import { createApplication } from '../app.mjs';import { loadConfig } from '../config/loader.mjs';
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'moonbridge-runtime-config-'));let app;let base;let token;let salesToken;let loaded;
async function api(pathname,method='GET',body,auth=token){const response=await fetch(`${base}${pathname}`,{method,headers:{'content-type':'application/json',authorization:`Bearer ${auth}`},body:body===undefined?undefined:JSON.stringify(body)});return{status:response.status,body:await response.json()};}
test.before(async()=>{loaded=loadConfig({databaseFile:path.join(temp,'config.db'),objectDirectory:path.join(temp,'objects')});loaded.config.server.port=0;app=await createApplication({loaded,silent:true});const address=await app.start();base=`http://127.0.0.1:${address.port}`;for(const username of ['admin','sales']){const result=await api('/api/auth/demo','POST',{username},null);if(username==='admin')token=result.body.data.token;else salesToken=result.body.data.token;}});
test.after(async()=>{if(app)await app.close();fs.rmSync(temp,{recursive:true,force:true});});
test('administrator can validate, save and delete isolated middleware overrides',async()=>{
 assert.equal((await api('/api/middleware/cache','PUT',{provider:'memory'},salesToken)).status,403);
 assert.equal((await api('/api/middleware/cache','PUT',{provider:'invalid'})).status,400);assert.equal((await api('/api/middleware/not-real','PUT',{provider:'memory'})).status,400);
 const saved=await api('/api/middleware/cache','PUT',{provider:'memory',prefix:'tenant-a:',connectionTimeoutMillis:'2600'});assert.equal(saved.status,200,JSON.stringify(saved.body));assert.equal(saved.body.data.restartRequired,true);
 const overrides=JSON.parse(fs.readFileSync(loaded.localConfigFile,'utf8'));assert.equal(overrides.cache.prefix,'tenant-a:');assert.equal(overrides.cache.connectionTimeoutMillis,2600);
 const status=await api('/api/middleware');assert.ok(status.body.data.runtime.overrides.includes('cache'));assert.ok(status.body.data.runtime.pendingRestart.includes('cache'));
 let reloaded=loadConfig({configFile:loaded.configFile,localConfigFile:loaded.localConfigFile});assert.equal(reloaded.config.cache.prefix,'tenant-a:');
 const removed=await api('/api/middleware/cache','DELETE');assert.equal(removed.body.data.deleted,true);assert.equal(removed.body.data.restoredToBase,true);
 reloaded=loadConfig({configFile:loaded.configFile,localConfigFile:loaded.localConfigFile});assert.equal(reloaded.config.cache.prefix,'moonbridge:');
});
test('middleware secrets are accepted but never returned by save or read APIs',async()=>{
 const saved=await api('/api/middleware/registry','PUT',{provider:'static',username:'demo',password:'top-secret-value'});assert.equal(saved.status,200);assert.ok(!JSON.stringify(saved.body).includes('top-secret-value'));
 const status=await api('/api/middleware');assert.ok(!JSON.stringify(status.body).includes('top-secret-value'));assert.ok(status.body.data.configSchema.database.fields.password);assert.ok(status.body.data.configSchema.objectStore.fields.secretKey);
 const file=JSON.parse(fs.readFileSync(loaded.localConfigFile,'utf8'));assert.equal(file.registry.password,'top-secret-value');
 await api('/api/middleware/registry','DELETE');const audits=await app.store.audits({limit:100});assert.ok(audits.some(item=>item.reason==='MIDDLEWARE_CONFIG_SAVED'));assert.ok(audits.some(item=>item.reason==='MIDDLEWARE_CONFIG_DELETED'));
});
