///|
/// Regression tests for the config-driven multi-entity query DAG planner and
/// interface semantic metadata validation.

///|
fn qd_schema(properties : Map[String, Json], required : Array[String]) -> Json {
  {
    "type": "object",
    "properties": Json::object(properties),
    "required": Json::array(required.map(v => @json.to_json(v))),
    "additionalProperties": false,
  }
}

///|
fn qd_string_prop() -> Json {
  { "type": "string" }
}

///|
fn qd_array_prop() -> Json {
  { "type": "array", "items": { "type": "string" } }
}

///|
fn qd_supplier_capability() -> Json {
  let props : Map[String, Json] = Map([])
  props["supplierId"] = qd_string_prop()
  {
    "id": "erp.supplier.search",
    "name": "供应商查询",
    "action": "read",
    "scope": "erp.supplier.read",
    "requestSchema": qd_schema(props, ["supplierId"]),
    "semantic": {
      "entity": "supplier",
      "operation": "search",
      "keywords": ["供应商", "厂商"],
      "targetField": "supplierId",
      "resultPath": "",
      "metrics": [],
      "relations": [],
    },
  }
}

///|
fn qd_purchase_capability() -> Json {
  let props : Map[String, Json] = Map([])
  props["supplierId"] = qd_string_prop()
  props["month"] = qd_string_prop()
  {
    "id": "erp.purchaseOrder.search",
    "name": "采购订单查询",
    "action": "read",
    "scope": "erp.purchaseOrder.read",
    "requestSchema": qd_schema(props, ["supplierId", "month"]),
    "semantic": {
      "entity": "purchaseOrder",
      "operation": "search",
      "keywords": ["采购单", "采购订单"],
      "resultPath": "items",
      "metrics": [
        {
          "code": "purchase_count",
          "label": "采购订单",
          "keywords": ["采购单", "采购订单"],
          "unit": "笔",
          "kind": "count",
        },
      ],
      "relations": [
        { "from": "purchaseOrder.supplierId", "to": "supplier.supplierId" },
      ],
    },
  }
}

///|
fn qd_receipt_capability() -> Json {
  let props : Map[String, Json] = Map([])
  props["purchaseOrderIds"] = qd_array_prop()
  props["month"] = qd_string_prop()
  {
    "id": "erp.receipt.search",
    "name": "入库单查询",
    "action": "read",
    "scope": "erp.receipt.read",
    "requestSchema": qd_schema(props, ["purchaseOrderIds", "month"]),
    "semantic": {
      "entity": "receipt",
      "operation": "search",
      "keywords": ["入库单", "入库"],
      "resultPath": "items",
      "metrics": [
        {
          "code": "receipt_count",
          "label": "入库单",
          "keywords": ["入库单", "入库"],
          "unit": "笔",
          "kind": "count",
        },
      ],
      "relations": [
        {
          "from": "receipt.purchaseOrderId",
          "to": "purchaseOrder.purchaseOrderId",
          "inputField": "purchaseOrderIds",
        },
      ],
    },
  }
}

///|
fn qd_supplier_domain_config() -> Json {
  {
    "capabilities": [
      qd_supplier_capability(),
      qd_purchase_capability(),
      qd_receipt_capability(),
    ],
  }
}

///|
fn qd_string_array(value : Json) -> Array[String] {
  match value {
    Json::Array(items) => items.map(item => {
      match item {
        Json::String(text) => text
        _ => ""
      }
    })
    _ => []
  }
}

///|
test "config-only supplier purchase receipt domain derives a deterministic multi-entity DAG" {
  let config = qd_supplier_domain_config()
  let goal = "查询 V-102 2026-11 供应商采购单和入库单"
  let plan = plan_query_dag(goal, config)
  assert_eq(dag_get(plan, "supported"), Json::boolean(true))
  assert_eq(dag_s(plan, "issue"), "")
  assert_eq(dag_s(dag_get(plan, "goal"), "target"), "V-102")
  assert_eq(dag_s(dag_get(plan, "goal"), "month"), "2026-11")
  assert_eq(qd_string_array(dag_get(plan, "matchedMetrics")), [
    "purchase_count",
    "receipt_count",
  ])
  assert_eq(dag_s(dag_get(plan, "root"), "entity"), "supplier")
  let steps = dag_arr(dag_get(plan, "steps"))
  assert_eq(steps.length(), 3)
  assert_eq(steps.map(step => dag_s(step, "id")), [
    "erp.supplier.search",
    "erp.purchaseOrder.search",
    "erp.receipt.search",
  ])
  let root = steps[0]
  assert_eq(qd_string_array(dag_get(root, "dependsOn")), [])
  assert_eq(dag_s(dag_get(root, "input"), "supplierId"), "V-102")
  let purchase = steps[1]
  assert_eq(qd_string_array(dag_get(purchase, "dependsOn")), [
    "erp.supplier.search",
  ])
  assert_eq(
    dag_s(dag_get(purchase, "bindings"), "supplierId"),
    "{{steps.erp.supplier.search.output.supplierId}}",
  )
  assert_eq(dag_s(dag_get(purchase, "input"), "month"), "2026-11")
  let receipt = steps[2]
  assert_eq(qd_string_array(dag_get(receipt, "dependsOn")), [
    "erp.purchaseOrder.search",
  ])
  assert_eq(
    dag_s(dag_get(receipt, "bindings"), "purchaseOrderIds"),
    "{{steps.erp.purchaseOrder.search.output.items[*].purchaseOrderId}}",
  )
  let groups = dag_arr(dag_get(plan, "parallelGroups"))
  assert_eq(groups.length(), 3)
  assert_eq(qd_string_array(groups[0]), ["erp.supplier.search"])
  assert_eq(qd_string_array(groups[1]), ["erp.purchaseOrder.search"])
  assert_eq(qd_string_array(groups[2]), ["erp.receipt.search"])
  let explanation = qd_string_array(dag_get(plan, "explanation"))
  assert_true(explanation.contains("ROOT:supplier:erp.supplier.search"))
  assert_true(
    explanation.contains("RELATION:supplier->purchaseOrder:supplierId"),
  )
  assert_true(
    explanation.contains("RELATION:purchaseOrder->receipt:purchaseOrderId"),
  )
  assert_true(
    dag_s(plan, "summary").contains(
      "supplier -> purchaseOrder -> receipt",
    ),
  )
  assert_eq(plan_query_dag(goal, config), plan)
}

///|
fn qd_warehouse_domain_config() -> Json {
  let warehouse_props : Map[String, Json] = Map([])
  warehouse_props["warehouseId"] = qd_string_prop()
  let stock_props : Map[String, Json] = Map([])
  stock_props["warehouseId"] = qd_string_prop()
  let movement_props : Map[String, Json] = Map([])
  movement_props["stockIds"] = qd_array_prop()
  {
    "capabilities": [
      {
        "id": "wms.warehouse.search",
        "name": "仓库查询",
        "action": "read",
        "scope": "wms.warehouse.read",
        "requestSchema": qd_schema(warehouse_props, ["warehouseId"]),
        "semantic": {
          "entity": "warehouse",
          "keywords": ["仓库", "仓"],
          "targetField": "warehouseId",
          "resultPath": "",
          "metrics": [],
        },
      },
      {
        "id": "wms.stock.search",
        "name": "库存查询",
        "action": "read",
        "scope": "wms.stock.read",
        "requestSchema": qd_schema(stock_props, ["warehouseId"]),
        "semantic": {
          "entity": "stock",
          "keywords": ["库存"],
          "resultPath": "items",
          "metrics": [
            { "code": "stock_count", "label": "库存", "keywords": ["库存"] },
          ],
          "relations": [
            { "from": "stock.warehouseId", "to": "warehouse.warehouseId" },
          ],
        },
      },
      {
        "id": "wms.movement.search",
        "name": "库存变动查询",
        "action": "read",
        "scope": "wms.movement.read",
        "requestSchema": qd_schema(movement_props, ["stockIds"]),
        "semantic": {
          "entity": "movement",
          "keywords": ["变动", "出入库"],
          "resultPath": "items",
          "metrics": [
            {
              "code": "movement_count",
              "label": "变动",
              "keywords": ["变动", "出入库"],
            },
          ],
          "relations": [
            {
              "from": "movement.stockId",
              "to": "stock.stockId",
              "inputField": "stockIds",
            },
          ],
        },
      },
    ],
  }
}

///|
test "adding an unrelated multi-entity domain requires configuration only" {
  let plan = plan_query_dag(
    "统计 W-9 2026-10 仓库库存和变动",
    qd_warehouse_domain_config(),
  )
  assert_eq(dag_get(plan, "supported"), Json::boolean(true))
  assert_eq(qd_string_array(dag_get(plan, "matchedMetrics")), [
    "movement_count",
    "stock_count",
  ])
  let steps = dag_arr(dag_get(plan, "steps"))
  assert_eq(steps.length(), 3)
  assert_eq(steps.map(step => dag_s(step, "entity")), [
    "warehouse",
    "stock",
    "movement",
  ])
  assert_eq(
    dag_s(dag_get(steps[1], "bindings"), "warehouseId"),
    "{{steps.wms.warehouse.search.output.warehouseId}}",
  )
  assert_eq(
    dag_s(dag_get(steps[2], "bindings"), "stockIds"),
    "{{steps.wms.stock.search.output.items[*].stockId}}",
  )
}

///|
test "planner explains missing relation, missing input and ambiguous roots" {
  let receipt = qd_receipt_capability()
  let receipt_semantic = dag_obj(dag_get(receipt, "semantic")).copy()
  receipt_semantic["relations"] = Json::array([])
  let receipt_without_relation : Json = {
    "id": "erp.receipt.search",
    "name": "入库单查询",
    "action": "read",
    "scope": "erp.receipt.read",
    "requestSchema": dag_get(receipt, "requestSchema"),
    "semantic": Json::object(receipt_semantic),
  }
  let missing_relation : Json = {
    "capabilities": [
      qd_supplier_capability(),
      qd_purchase_capability(),
      receipt_without_relation,
    ],
  }
  let plan = plan_query_dag(
    "查询 V-102 2026-11 供应商采购单和入库单",
    missing_relation,
  )
  assert_eq(dag_get(plan, "supported"), Json::boolean(false))
  assert_eq(dag_s(plan, "issue"), "MISSING_RELATION")
  assert_eq(dag_s(plan, "detail"), "unreachable:receipt")

  let missing_metric : Json = {
    "capabilities": [qd_supplier_capability(), qd_purchase_capability()],
  }
  let metric_plan = plan_query_dag(
    "查询 V-102 2026-11 入库单",
    missing_metric,
  )
  assert_eq(dag_get(metric_plan, "supported"), Json::boolean(false))
  assert_eq(dag_s(metric_plan, "issue"), "NEEDS_INPUT")
  assert_eq(dag_s(metric_plan, "detail"), "METRIC_REQUIRED")

  let no_month = plan_query_dag(
    "查询 V-102 供应商采购单",
    qd_supplier_domain_config(),
  )
  assert_eq(dag_get(no_month, "supported"), Json::boolean(false))
  assert_eq(dag_s(no_month, "issue"), "NEEDS_INPUT")
  assert_eq(dag_s(no_month, "detail"), "MONTH_REQUIRED")

  let no_target = plan_query_dag(
    "查询 2026-11 供应商采购单",
    qd_supplier_domain_config(),
  )
  assert_eq(dag_get(no_target, "supported"), Json::boolean(false))
  assert_eq(dag_s(no_target, "issue"), "NEEDS_INPUT")
  assert_eq(dag_s(no_target, "detail"), "TARGET_REQUIRED")

  let ambiguous : Json = {
    "capabilities": [
      {
        "id": "erp.supplier.search",
        "name": "供应商查询",
        "action": "read",
        "scope": "erp.supplier.read",
        "requestSchema": qd_schema({ "supplierId": qd_string_prop() }, [
          "supplierId",
        ]),
        "semantic": {
          "entity": "supplier",
          "keywords": ["供应商"],
          "targetField": "supplierId",
          "resultPath": "",
          "root": true,
          "metrics": [],
        },
      },
      {
        "id": "erp.customer.search",
        "name": "客户查询",
        "action": "read",
        "scope": "erp.customer.read",
        "requestSchema": qd_schema({ "customerId": qd_string_prop() }, [
          "customerId",
        ]),
        "semantic": {
          "entity": "customer",
          "keywords": ["供应商"],
          "targetField": "customerId",
          "resultPath": "",
          "root": true,
          "metrics": [],
        },
      },
      {
        "id": "erp.order.search",
        "name": "订单查询",
        "action": "read",
        "scope": "erp.order.read",
        "requestSchema": qd_schema({
          "supplierId": qd_string_prop(),
          "customerId": qd_string_prop(),
        }, ["supplierId", "customerId"]),
        "semantic": {
          "entity": "order",
          "keywords": ["订单"],
          "resultPath": "items",
          "metrics": [
            { "code": "order_count", "label": "订单", "keywords": ["订单"] },
          ],
          "relations": [
            { "from": "order.supplierId", "to": "supplier.supplierId" },
            { "from": "order.customerId", "to": "customer.customerId" },
          ],
        },
      },
    ],
  }
  let ambiguous_plan = plan_query_dag("查询 C-102 2026-11 供应商订单", ambiguous)
  assert_eq(dag_get(ambiguous_plan, "supported"), Json::boolean(false))
  assert_eq(dag_s(ambiguous_plan, "issue"), "AMBIGUOUS_ENTITY")
}

///|
test "static validation rejects unresolved input, scalar cardinality, writes, cycles and bad semantics" {
  let scalar_mismatch : Json = {
    "capabilities": [
      qd_supplier_capability(),
      qd_purchase_capability(),
      {
        "id": "erp.receipt.search",
        "name": "入库单查询",
        "action": "read",
        "scope": "erp.receipt.read",
        "requestSchema": qd_schema({
          "purchaseOrderId": qd_string_prop(),
          "month": qd_string_prop(),
        }, ["purchaseOrderId", "month"]),
        "semantic": {
          "entity": "receipt",
          "keywords": ["入库单"],
          "resultPath": "items",
          "metrics": [
            {
              "code": "receipt_count",
              "label": "入库单",
              "keywords": ["入库单"],
            },
          ],
          "relations": [
            {
              "from": "receipt.purchaseOrderId",
              "to": "purchaseOrder.purchaseOrderId",
            },
          ],
        },
      },
    ],
  }
  let cardinality = plan_query_dag(
    "查询 V-102 2026-11 供应商采购单和入库单",
    scalar_mismatch,
  )
  assert_eq(dag_s(cardinality, "issue"), "CARDINALITY_UNSUPPORTED")

  let write_config : Json = {
    "capabilities": [
      {
        "id": "erp.receipt.search",
        "name": "入库单查询",
        "action": "write",
        "scope": "erp.receipt.write",
        "requestSchema": qd_schema({ "receiptId": qd_string_prop() }, [
          "receiptId",
        ]),
        "semantic": {
          "entity": "receipt",
          "keywords": ["入库单"],
          "targetField": "receiptId",
          "resultPath": "",
          "metrics": [
            {
              "code": "receipt_count",
              "label": "入库单",
              "keywords": ["入库单"],
            },
          ],
        },
      },
    ],
  }
  let write_plan = plan_query_dag("查询 R-1 2026-11 入库单", write_config)
  assert_eq(dag_s(write_plan, "issue"), "WRITE_NOT_SUPPORTED")

  let cycle : Json = {
    "capabilities": [
      {
        "id": "a.read",
        "name": "A",
        "action": "read",
        "scope": "a.read",
        "requestSchema": qd_schema({ "bId": qd_string_prop() }, ["bId"]),
        "semantic": {
          "entity": "a",
          "keywords": ["甲"],
          "metrics": [{ "code": "a_count", "keywords": ["甲"] }],
          "relations": [{ "from": "a.bId", "to": "b.bId" }],
        },
      },
      {
        "id": "b.read",
        "name": "B",
        "action": "read",
        "scope": "b.read",
        "requestSchema": qd_schema({ "aId": qd_string_prop() }, ["aId"]),
        "semantic": {
          "entity": "b",
          "keywords": ["乙"],
          "metrics": [{ "code": "b_count", "keywords": ["乙"] }],
          "relations": [{ "from": "b.aId", "to": "a.aId" }],
        },
      },
    ],
  }
  let cycle_plan = plan_query_dag("查询 X-1 2026-11 甲", cycle)
  assert_eq(dag_s(cycle_plan, "issue"), "PLANNER_CONFIG_INVALID")
  assert_eq(dag_s(cycle_plan, "detail"), "RELATION_CYCLE")

  let supplier = qd_supplier_capability()
  assert_eq(validate_interface_semantic(@json.null), None)
  assert_eq(validate_interface_semantic(Json::empty_object()), None)
  assert_eq(validate_interface_semantic(dag_get(supplier, "semantic")), None)
  assert_eq(
    validate_interface_semantic({
      "entity": "supplier",
      "keywords": ["供应商"],
      "relations": [{ "from": "supplier.id", "to": "supplier.id" }],
    }),
    Some("SEMANTIC_INVALID_RELATIONS"),
  )
  assert_eq(
    validate_interface_semantic({ "entity": "bad entity" }),
    Some("SEMANTIC_INVALID_ENTITY"),
  )
  assert_eq(
    validate_interface_semantic({ "entity": "supplier", "unknown": true }),
    Some("SEMANTIC_UNKNOWN_FIELD"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplier",
      "metrics": [{ "code": "a" }, { "code": "a" }],
    }),
    Some("SEMANTIC_INVALID_METRICS"),
  )
}

///|
test "binding resolver preserves types, flattens wildcard arrays and fails closed" {
  let outputs : Json = {
    "erp.supplier.search": { "supplierId": "V-102", "name": "示例供应商" },
    "erp.purchaseOrder.search": {
      "items": [
        { "purchaseOrderId": "P-1" },
        { "purchaseOrderId": "P-2" },
        { "purchaseOrderId": "P-1" },
      ],
    },
  }
  assert_eq(
    resolve_query_binding(
      "{{steps.erp.supplier.search.output.supplierId}}",
      outputs,
    ),
    Some(Json::string("V-102")),
  )
  assert_eq(
    resolve_query_binding(
      "{{steps.erp.purchaseOrder.search.output.items[*].purchaseOrderId}}",
      outputs,
    ),
    Some(Json::array([Json::string("P-1"), Json::string("P-2")])),
  )
  assert_eq(
    resolve_query_binding(
      "编号 {{steps.erp.supplier.search.output.supplierId}}",
      outputs,
    ),
    Some(Json::string("编号 V-102")),
  )
  assert_eq(
    resolve_query_binding("{{steps.missing.output.id}}", outputs),
    None,
  )
  assert_eq(
    resolve_query_binding(
      "{{steps.erp.supplier.search.output.missing}}",
      outputs,
    ),
    None,
  )
  assert_eq(
    resolve_query_binding(
      "{{steps.erp.purchaseOrder.search.output.items[*].missing}}",
      outputs,
    ),
    None,
  )
}

///|
fn qd_supplier_note_write_capability() -> Json {
  let props : Map[String, Json] = Map([])
  props["supplierId"] = qd_string_prop()
  props["note"] = qd_string_prop()
  {
    "id": "erp.supplier.notePreview",
    "name": "供应商备注变更预检",
    "action": "write",
    "scope": "erp.supplier.write",
    "requestSchema": qd_schema(props, ["supplierId", "note"]),
    "semantic": {
      "entity": "supplierNote",
      "operation": "updateNote",
      "keywords": ["备注"],
      "resultPath": "",
      "valueFields": [
        { "field": "note", "keywords": ["改为"], "maxLength": 80 },
      ],
      "relations": [
        { "from": "supplierNote.supplierId", "to": "supplier.supplierId" },
      ],
    },
  }
}

///|
fn qd_supplier_write_config() -> Json {
  {
    "capabilities": [
      qd_supplier_capability(),
      qd_purchase_capability(),
      qd_receipt_capability(),
      qd_supplier_note_write_capability(),
    ],
  }
}

///|
test "write preview DAG plans read prerequisites and extracts configured values" {
  let config = qd_supplier_write_config()
  let plan = plan_write_preview_dag("把 V-102 供应商备注改为每周三对账", config)
  assert_eq(dag_get(plan, "supported"), Json::boolean(true))
  assert_eq(dag_s(plan, "issue"), "")
  assert_eq(dag_s(plan, "matchedWrite"), "erp.supplier.notePreview")
  assert_eq(dag_get(plan, "previewOnly"), Json::boolean(true))
  let steps = dag_arr(dag_get(plan, "steps"))
  assert_eq(steps.length(), 2)
  assert_eq(dag_s(steps[0], "id"), "erp.supplier.search")
  assert_eq(dag_get(steps[0], "previewOnly"), Json::boolean(false))
  let write = steps[1]
  assert_eq(dag_s(write, "id"), "erp.supplier.notePreview")
  assert_eq(dag_get(write, "previewOnly"), Json::boolean(true))
  assert_eq(qd_string_array(dag_get(write, "dependsOn")), [
    "erp.supplier.search",
  ])
  assert_eq(
    dag_s(dag_get(write, "bindings"), "supplierId"),
    "{{steps.erp.supplier.search.output.supplierId}}",
  )
  assert_eq(dag_s(dag_get(write, "input"), "note"), "每周三对账")
  assert_eq(dag_s(dag_get(write, "input"), "supplierId"), "")
  let explanation = qd_string_array(dag_get(plan, "explanation"))
  assert_true(
    explanation.contains(
      "WRITE:erp.supplier.notePreview:supplierNote:updateNote",
    ),
  )
  assert_true(explanation.contains("VALUE:erp.supplier.notePreview.note"))
  assert_true(explanation.contains("PREVIEW_ONLY:erp.supplier.notePreview"))
  assert_true(dag_s(plan, "summary").contains("预检"))
  assert_true(dag_s(plan, "summary").contains("不会自动执行"))

  let terminated = plan_write_preview_dag(
    "把 V-102 供应商备注改为每周三对账，谢谢",
    config,
  )
  let terminated_steps = dag_arr(dag_get(terminated, "steps"))
  assert_eq(
    dag_s(dag_get(terminated_steps[1], "input"), "note"),
    "每周三对账",
  )
  assert_eq(plan_write_preview_dag("把 V-102 供应商备注改为每周三对账", config), plan)
  let combined = plan_write_preview_dag(
    "查询 V-102 2026-11 供应商采购单并备注改为每周三对账",
    config,
  )
  let combined_steps = dag_arr(dag_get(combined, "steps"))
  assert_eq(combined_steps.length(), 3)
  assert_eq(combined_steps.map(step => dag_s(step, "id")), [
    "erp.supplier.search",
    "erp.purchaseOrder.search",
    "erp.supplier.notePreview",
  ])
  assert_eq(dag_get(combined_steps[2], "previewOnly"), Json::boolean(true))
}

///|
test "write preview planner fails closed on missing values, ambiguity and write boundaries" {
  let config = qd_supplier_write_config()
  let missing = plan_write_preview_dag("把 V-102 供应商备注整理一下", config)
  assert_eq(dag_get(missing, "supported"), Json::boolean(false))
  assert_eq(dag_s(missing, "issue"), "NEEDS_INPUT")
  assert_eq(
    dag_s(missing, "detail"),
    "VALUE_REQUIRED:erp.supplier.notePreview.note",
  )
  assert_eq(dag_s(missing, "matchedWrite"), "erp.supplier.notePreview")

  let too_long = plan_write_preview_dag(
    "把 V-102 供应商备注改为" + "很长的备注".repeat(30),
    config,
  )
  assert_eq(dag_s(too_long, "issue"), "NEEDS_INPUT")
  assert_eq(
    dag_s(too_long, "detail"),
    "VALUE_REQUIRED:erp.supplier.notePreview.note",
  )

  let no_intent = plan_write_preview_dag(
    "查询 V-102 2026-11 供应商采购单",
    config,
  )
  assert_eq(dag_get(no_intent, "supported"), Json::boolean(false))
  assert_eq(dag_s(no_intent, "issue"), "NO_WRITE_INTENT")
  assert_eq(dag_s(no_intent, "matchedWrite"), "")

  let duplicate_write = qd_supplier_note_write_capability()
  let duplicate : Json = {
    "id": "erp.supplier.notePreview2",
    "name": "供应商备注变更预检二",
    "action": "write",
    "scope": "erp.supplier.write",
    "requestSchema": dag_get(duplicate_write, "requestSchema"),
    "semantic": {
      "entity": "supplierNote2",
      "operation": "updateNote2",
      "keywords": ["备注"],
      "resultPath": "",
      "valueFields": [
        { "field": "note", "keywords": ["改为"], "maxLength": 80 },
      ],
      "relations": [
        { "from": "supplierNote2.supplierId", "to": "supplier.supplierId" },
      ],
    },
  }
  let ambiguous = plan_write_preview_dag("把 V-102 供应商备注改为每周三对账", {
    "capabilities": [
      qd_supplier_capability(),
      qd_supplier_note_write_capability(),
      duplicate,
    ],
  })
  assert_eq(dag_s(ambiguous, "issue"), "AMBIGUOUS_WRITE")
  assert_eq(
    dag_s(ambiguous, "detail"),
    "writes:erp.supplier.notePreview,erp.supplier.notePreview2",
  )
  assert_true(!dag_s(ambiguous, "matchedWrite").is_empty())

  let metrics_write = dag_obj(
    dag_get(qd_supplier_note_write_capability(), "semantic"),
  ).copy()
  metrics_write["metrics"] = Json::array([
    { "code": "note_count", "keywords": ["备注"] },
  ])
  let with_metrics : Json = {
    "id": "erp.supplier.notePreview",
    "name": "供应商备注变更预检",
    "action": "write",
    "scope": "erp.supplier.write",
    "requestSchema": dag_get(qd_supplier_note_write_capability(), "requestSchema"),
    "semantic": Json::object(metrics_write),
  }
  let metrics_plan = plan_write_preview_dag(
    "把 V-102 供应商备注改为每周三对账",
    {
      "capabilities": [qd_supplier_capability(), with_metrics],
    },
  )
  assert_eq(dag_s(metrics_plan, "issue"), "PLANNER_CONFIG_INVALID")
  assert_eq(
    dag_s(metrics_plan, "detail"),
    "WRITE_METRICS:erp.supplier.notePreview",
  )

  let no_target = plan_write_preview_dag("把供应商备注改为每周三对账", config)
  assert_eq(dag_s(no_target, "issue"), "NEEDS_INPUT")
  assert_eq(dag_s(no_target, "detail"), "TARGET_REQUIRED")
  assert_eq(dag_s(no_target, "matchedWrite"), "erp.supplier.notePreview")

  let conflicting_semantic = dag_obj(
    dag_get(qd_supplier_note_write_capability(), "semantic"),
  ).copy()
  conflicting_semantic["valueFields"] = Json::array([
    { "field": "supplierId", "keywords": ["改为"] },
  ])
  let conflicting_write : Json = {
    "id": "erp.supplier.notePreview",
    "name": "供应商备注变更预检",
    "action": "write",
    "scope": "erp.supplier.write",
    "requestSchema": dag_get(qd_supplier_note_write_capability(), "requestSchema"),
    "semantic": Json::object(conflicting_semantic),
  }
  let conflict_plan = plan_write_preview_dag(
    "把 V-102 供应商备注改为每周三对账",
    {
      "capabilities": [qd_supplier_capability(), conflicting_write],
    },
  )
  assert_eq(dag_s(conflict_plan, "issue"), "PLANNER_CONFIG_INVALID")
  assert_eq(
    dag_s(conflict_plan, "detail"),
    "VALUE_FIELD_CONFLICT:erp.supplier.notePreview.supplierId",
  )

  let dependent_read : Json = {
    "id": "erp.note.audit",
    "name": "备注审计",
    "action": "read",
    "scope": "erp.note.read",
    "requestSchema": qd_schema({
      "supplierNote": { "type": "object" },
    }, ["supplierNote"]),
    "semantic": {
      "entity": "noteAudit",
      "keywords": ["审计"],
      "metrics": [{ "code": "audit_count", "keywords": ["审计"] }],
      "relations": [
        { "from": "noteAudit.supplierId", "to": "supplierNote.supplierId" },
      ],
    },
  }
  let dependency_plan = plan_write_preview_dag(
    "把 V-102 供应商备注改为每周三对账",
    {
      "capabilities": [
        qd_supplier_capability(),
        qd_supplier_note_write_capability(),
        dependent_read,
      ],
    },
  )
  assert_eq(dag_s(dependency_plan, "issue"), "WRITE_NOT_SUPPORTED")
  assert_eq(
    dag_s(dependency_plan, "detail"),
    "WRITE_DEPENDENCY:noteAudit",
  )
}

///|
test "semantic validation constrains write value fields" {
  let valid : Json = {
    "entity": "supplierNote",
    "operation": "updateNote",
    "keywords": ["备注"],
    "valueFields": [
      { "field": "note", "keywords": ["改为"], "maxLength": 80 },
    ],
  }
  assert_eq(validate_interface_semantic(valid), None)
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": { "field": "note" },
    }),
    Some("SEMANTIC_INVALID_VALUE_FIELDS"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": [{ "field": "note", "keywords": ["改为"], "extra": 1 }],
    }),
    Some("SEMANTIC_UNKNOWN_VALUE_FIELD"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": [
        { "field": "note", "keywords": ["改为"] },
        { "field": "note", "keywords": ["改成"] },
      ],
    }),
    Some("SEMANTIC_INVALID_VALUE_FIELDS"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": [{ "field": "note", "keywords": [] }],
    }),
    Some("SEMANTIC_INVALID_VALUE_KEYWORDS"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": [{
        "field": "note",
        "keywords": ["a", "b", "c", "d", "e", "f", "g", "h", "i"],
      }],
    }),
    Some("SEMANTIC_INVALID_VALUE_KEYWORDS"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": [{ "field": "note", "keywords": ["改为"], "maxLength": 0 }],
    }),
    Some("SEMANTIC_INVALID_VALUE_LENGTH"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": [{ "field": "note", "keywords": ["改为"], "maxLength": 1.5 }],
    }),
    Some("SEMANTIC_INVALID_VALUE_LENGTH"),
  )
  assert_eq(
    validate_interface_semantic({
      "entity": "supplierNote",
      "valueFields": [{ "field": "note", "keywords": ["改为"], "maxLength": 501 }],
    }),
    Some("SEMANTIC_INVALID_VALUE_LENGTH"),
  )
}
