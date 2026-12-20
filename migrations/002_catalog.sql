-- Initial built-in contracts require a compatible, explicitly configured ERP adapter.
BEGIN;
INSERT INTO bridge.definitions(code,version,spec,status,author) VALUES
('sales.customer_month',1,'{"type":"query","subject":"customerId","name":"客户月度经营核对","risk":"R1","period":true,"metrics":[
{"code":"order_count","source":"orders","key":"orderId","date":"placedAt","states":["CONFIRMED","SHIPPED"],"kind":"count"},
{"code":"shipment_count","source":"shipments","key":"shipmentId","date":"shippedAt","states":["SHIPPED"],"kind":"count"},
{"code":"posted_gross_profit","source":"postings","key":"entryId","date":"postedAt","states":["POSTED"],"kind":"difference","left":"netRevenue","right":"cost"}]}','PUBLISHED','bootstrap'),
('procurement.supplier_month',1,'{"type":"query","subject":"supplierId","name":"供应商采购月报","risk":"R1","period":true,"metrics":[
{"code":"purchase_count","source":"purchases","key":"purchaseId","date":"orderedAt","states":["CONFIRMED"],"kind":"count"}]}','PUBLISHED','bootstrap'),
('crm.customer_note_update',1,'{"type":"write","subject":"customerId","name":"客户备注变更","risk":"R2"}','PUBLISHED','bootstrap')
ON CONFLICT(code,version) DO NOTHING;
COMMIT;
