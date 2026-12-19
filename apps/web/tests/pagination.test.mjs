import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApplication } from '../app.mjs';
import { loadConfig } from '../config/loader.mjs';

const temp=fs.mkdtempSync(path.join(os.tmpdir(),'moonbridge-pagination-')); let app; let base; let token; let salesToken;
async function api(pathname,auth=token){const response=await fetch(`${base}${pathname}`,{headers:{authorization:`Bearer ${auth}`}});return{status:response.status,body:await response.json()};}
test.before(async()=>{
 const loaded=loadConfig({databaseFile:path.join(temp,'pagination.db'),objectDirectory:path.join(temp,'objects')});loaded.config.server.port=0;app=await createApplication({loaded,silent:true});const address=await app.start();base=`http://127.0.0.1:${address.port}`;
 const login=async username=>{const response=await fetch(`${base}/api/auth/demo`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({username})});return(await response.json()).data.token;};token=await login('admin');salesToken=await login('sales');
 const timestamp=new Date().toISOString();for(let index=0;index<25;index++)await app.store.insert('records',{id:`CUS-PAGE-${String(index).padStart(2,'0')}`,tenant_id:'default',resource_type:'customer',title:`分页验收客户 ${String(index).padStart(2,'0')}`,content:index%2?'分页偶数组':'分页奇数组',department_id:index===0?'dept-finance':'dept-sales',status:index%5===0?'disabled':'active',owner:'分页测试',version:1,created_by:'user-admin',created_at:timestamp,updated_at:timestamp,deleted_at:null});
});
test.after(async()=>{if(app)await app.close();fs.rmSync(temp,{recursive:true,force:true});});

test('business records are permission-filtered before server pagination',async()=>{
 const page=await api('/api/records?resourceType=customer&page=2&pageSize=10');assert.equal(page.status,200);assert.equal(page.body.data.total,28);assert.equal(page.body.data.items.length,10);assert.equal(page.body.data.page,2);assert.equal(page.body.data.pageCount,3);
 const last=await api('/api/records?resourceType=customer&page=99&pageSize=10');assert.equal(last.body.data.page,3);assert.equal(last.body.data.items.length,8);
 const filtered=await api('/api/records?resourceType=customer&page=1&pageSize=10&query=分页奇数组&departmentId=dept-sales&status=active');assert.ok(filtered.body.data.total>0);assert.ok(filtered.body.data.items.every(item=>item.title.includes('分页')&&item.departmentId==='dept-sales'&&item.status==='active'));
 const sales=await api('/api/records?resourceType=customer&page=1&pageSize=50',salesToken);assert.ok(sales.body.data.items.every(item=>item.departmentId==='dept-sales'));assert.ok(!sales.body.data.items.some(item=>item.id==='CUS-PAGE-00'));assert.ok(sales.body.data.total<28);
});

test('primary catalogs expose consistent server pagination and preserve legacy unpaged responses',async()=>{
 const interfaces=await api('/api/interfaces?page=2&pageSize=5');assert.equal(interfaces.body.data.items.length,5);assert.equal(interfaces.body.data.page,2);assert.ok(interfaces.body.data.total>=14);
 const core=await api('/api/interfaces?page=1&pageSize=20&serviceId=service-core');assert.ok(core.body.data.items.every(item=>item.serviceId==='service-core'));
 const legacy=await api('/api/interfaces');assert.ok(legacy.body.data.items.length>=14);assert.equal(legacy.body.data.page,undefined);
 for(const [route,minimum] of [['agents',4],['model-providers',0],['integration/catalog',4]]){const result=await api(`/api/${route}?page=1&pageSize=2`);assert.equal(result.status,200,route);assert.equal(result.body.data.page,1);assert.equal(result.body.data.pageSize,2);assert.ok(result.body.data.total>=minimum,route);assert.ok(result.body.data.items.length<=2);}
 for(const route of ['agent-runs','knowledge-bases','tools']){const result=await api(`/api/${route}?page=1&pageSize=8`);assert.equal(result.status,200,route);assert.equal(result.body.data.page,1);assert.equal(result.body.data.pageSize,8);assert.ok(Number.isInteger(result.body.data.total));}
 const baseData=await api('/api/base-data?page=2&pageSize=2&category=business_type');assert.equal(baseData.body.data.items.length,2);assert.equal(baseData.body.data.page,2);assert.ok(baseData.body.data.total>=6);assert.ok(baseData.body.data.categoryCounts.business_type>=6);assert.ok(baseData.body.data.categories.length>0);
});
