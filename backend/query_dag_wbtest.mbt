///|
/// Regression tests for the native semantic DAG orchestration bridge:
/// interface metadata to planner steps, step contract validation and runtime
/// binding resolution from shared state.

///|
fn bq_schema(properties : Map[String, Json], required : Array[String]) -> Json {
  {
    "type": "object",
    "properties": Json::object(properties),
    "required": Json::array(required.map(v => @json.to_json(v))),
    "additionalProperties": false,
  }
}

///|
fn bq_iface(
  id : String,
  name : String,
  scope : String,
  schema : Json,
  semantic : Json,
) -> Json {
  {
    "id": id,
    "name": name,
    "action": "read",
    "scope": scope,
    "request_schema": schema,
    "response_mapping": {
      "departmentField": "department",
      "semantic": semantic,
    },
  }
}

///|
fn bq_supplier_interfaces() -> Array[Json] {
  let supplier_props : Map[String, Json] = Map([])
  supplier_props["supplierId"] = { "type": "string" }
  let purchase_props : Map[String, Json] = Map([])
  purchase_props["supplierId"] = { "type": "string" }
  purchase_props["month"] = { "type": "string" }
  let receipt_props : Map[String, Json] = Map([])
  receipt_props["purchaseOrderIds"] = {
    "type": "array",
    "items": { "type": "string" },
  }
  receipt_props["month"] = { "type": "string" }
  [
    bq_iface(
      "erp.supplier.search",
      "供应商查询",
      "erp.read",
      bq_schema(supplier_props, ["supplierId"]),
      {
        "entity": "supplier",
        "keywords": ["供应商"],
        "targetField": "supplierId",
        "resultPath": "",
        "metrics": [],
      },
    ),
    bq_iface(
      "erp.purchaseOrder.search",
      "采购订单查询",
      "erp.read",
      bq_schema(purchase_props, ["supplierId", "month"]),
      {
        "entity": "purchaseOrder",
        "keywords": ["采购单", "采购订单"],
        "resultPath": "items",
        "metrics": [
          {
            "code": "purchase_count",
            "label": "采购订单",
            "keywords": ["采购单", "采购订单"],
          },
        ],
        "relations": [
          { "from": "purchaseOrder.supplierId", "to": "supplier.supplierId" },
        ],
      },
    ),
    bq_iface(
      "erp.receipt.search",
      "入库单查询",
      "erp.read",
      bq_schema(receipt_props, ["purchaseOrderIds", "month"]),
      {
        "entity": "receipt",
        "keywords": ["入库单", "入库"],
        "resultPath": "items",
        "metrics": [
          {
            "code": "receipt_count",
            "label": "入库单",
            "keywords": ["入库单", "入库"],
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
    ),
  ]
}

///|
fn bq_agents() -> Array[Json] {
  [
    {
      "id": "agent.executor",
      "name": "执行 Agent",
      "scopes": ["erp.read"],
      "status": "active",
    },
  ]
}

///|
fn bq_reject_code(f : () -> Unit raise) -> String {
  try {
    f()
    ""
  } catch {
    Reject(_, reason) => reason
    _ => "UNKNOWN"
  }
}

///|
test "semantic interfaces produce a config-driven DAG mapped to orchestration steps" {
  let interfaces = bq_supplier_interfaces()
  let result = semantic_interface_plan(
    "查询 V-102 2026-11 供应商采购单和入库单",
    interfaces,
    bq_agents(),
  )
  assert_eq(result == @json.null, false)
  if result is { "handled": handled, "plan": plan, .. } {
    assert_eq(handled, Json::boolean(true))
    assert_eq(get(plan, "issue"), Json::string(""))
    let steps = arr(get(plan, "steps"))
    assert_eq(steps.length(), 3)
    let supplier = steps[0]
    assert_eq(s(supplier, "interfaceId"), "erp.supplier.search")
    assert_eq(s(supplier, "agentId"), "agent.executor")
    assert_eq(s(get(supplier, "input"), "supplierId"), "V-102")
    let purchase = steps[1]
    assert_eq(s(purchase, "interfaceId"), "erp.purchaseOrder.search")
    assert_eq(strings(get(purchase, "dependsOn")), ["erp.supplier.search"])
    assert_eq(
      s(get(purchase, "bindings"), "supplierId"),
      "{{steps.erp.supplier.search.output.supplierId}}",
    )
    assert_eq(s(get(purchase, "input"), "month"), "2026-11")
    let receipt = steps[2]
    assert_eq(s(receipt, "interfaceId"), "erp.receipt.search")
    assert_eq(strings(get(receipt, "dependsOn")), ["erp.purchaseOrder.search"])
    assert_eq(
      s(get(receipt, "bindings"), "purchaseOrderIds"),
      "{{steps.erp.purchaseOrder.search.output.items[*].purchaseOrderId}}",
    )
    assert_true(strings(get(plan, "explanation")).contains("BINDING:erp.receipt.search.purchaseOrderIds={{steps.erp.purchaseOrder.search.output.items[*].purchaseOrderId}}"))
  } else {
    fail("semantic plan result shape mismatch")
  }
}

///|
test "interfaces without semantic metadata stay on the legacy planner and missing agents fail closed" {
  let plain : Array[Json] = [
    {
      "id": "demo.sales.orders",
      "name": "客户订单查询",
      "action": "read",
      "scope": "sales.customer_month",
      "request_schema": bq_schema({ "customerId": { "type": "string" } }, [
        "customerId",
      ]),
      "response_mapping": { "departmentField": "department" },
    },
  ]
  let legacy = semantic_interface_plan("查询订单", plain, bq_agents())
  assert_eq(get(legacy, "handled"), Json::boolean(false))
  assert_eq(get(legacy, "plan"), @json.null)

  let no_agent = semantic_interface_plan(
    "查询 V-102 2026-11 供应商采购单和入库单",
    bq_supplier_interfaces(),
    [],
  )
  assert_eq(get(no_agent, "handled"), Json::boolean(true))
  let plan = get(no_agent, "plan")
  assert_eq(s(plan, "issue"), "AGENT_MISSING")
  assert_eq(arr(get(plan, "steps")).length(), 0)
  assert_true(s(plan, "summary").contains("AGENT_MISSING"))
  let explanation = strings(get(plan, "explanation"))
  assert_true(explanation.contains("ISSUE:AGENT_MISSING:erp.supplier.search"))

  let missing_target = semantic_interface_plan(
    "查询 2026-11 入库单",
    bq_supplier_interfaces(),
    bq_agents(),
  )
  assert_eq(get(missing_target, "handled"), Json::boolean(true))
  let missing_plan = get(missing_target, "plan")
  assert_eq(s(missing_plan, "issue"), "NEEDS_INPUT")
  assert_eq(s(missing_plan, "detail"), "TARGET_REQUIRED")
  assert_true(s(missing_plan, "summary").contains("TARGET_REQUIRED"))
}

///|
test "worker resolves step bindings from shared state and fails closed on gaps or conflicts" {
  let shared : Json = {
    "0:erp.supplier.search": { "supplierId": "V-102" },
    "1:erp.purchaseOrder.search": {
      "items": [
        { "purchaseOrderId": "P-1" },
        { "purchaseOrderId": "P-2" },
        { "purchaseOrderId": "P-1" },
      ],
    },
  }
  let checkpoint : Json = {
    "definitionVersion": 1,
    "dependsOn": ["erp.purchaseOrder.search"],
    "bindings": {
      "supplierId": "{{steps.erp.supplier.search.output.supplierId}}",
      "purchaseOrderIds": "{{steps.erp.purchaseOrder.search.output.items[*].purchaseOrderId}}",
    },
  }
  let resolved = resolve_orchestration_step_input(
    { "month": "2026-11" },
    checkpoint,
    shared,
  )
  assert_eq(s(resolved, "month"), "2026-11")
  assert_eq(s(resolved, "supplierId"), "V-102")
  assert_eq(get(resolved, "purchaseOrderIds"), Json::array([
    Json::string("P-1"),
    Json::string("P-2"),
  ]))

  let missing_checkpoint : Json = {
    "definitionVersion": 1,
    "dependsOn": ["erp.supplier.search"],
    "bindings": {
      "supplierId": "{{steps.erp.missing.output.supplierId}}",
    },
  }
  assert_eq(
    bq_reject_code(() => {
      ignore(
        resolve_orchestration_step_input(
          { "month": "2026-11" },
          missing_checkpoint,
          shared,
        ),
      )
    }),
    "UNRESOLVED_PARAMETER",
  )

  let conflict_checkpoint : Json = {
    "definitionVersion": 1,
    "dependsOn": ["erp.supplier.search"],
    "bindings": { "supplierId": "{{steps.erp.supplier.search.output.supplierId}}" },
  }
  assert_eq(
    bq_reject_code(() => {
      ignore(
        resolve_orchestration_step_input(
          { "supplierId": "V-102" },
          conflict_checkpoint,
          shared,
        ),
      )
    }),
    "BINDING_CONFLICT",
  )
}

///|
test "orchestration step contract statically validates bindings, dependencies and required inputs" {
  let props : Map[String, Json] = Map([])
  props["supplierId"] = { "type": "string" }
  props["month"] = { "type": "string" }
  let schema = bq_schema(props, ["supplierId", "month"])
  let earlier = ["erp.supplier.search"]
  assert_eq(
    bq_reject_code(() => {
      validate_orchestration_step_contract(
        schema,
        { "month": "2026-11" },
        { "supplierId": "{{steps.erp.supplier.search.output.supplierId}}" },
        earlier,
      )
    }),
    "",
  )
  assert_eq(
    bq_reject_code(() => {
      validate_orchestration_step_contract(
        schema,
        { "month": "2026-11" },
        { "supplierId": "{{steps.erp.other.output.supplierId}}" },
        earlier,
      )
    }),
    "ORCHESTRATION_INVALID_BINDING",
  )
  assert_eq(
    bq_reject_code(() => {
      validate_orchestration_step_contract(
        schema,
        { "month": "2026-11" },
        { "unknown": "{{steps.erp.supplier.search.output.supplierId}}" },
        earlier,
      )
    }),
    "ORCHESTRATION_INVALID_STEP",
  )
  assert_eq(
    bq_reject_code(() => {
      validate_orchestration_step_contract(
        schema,
        { "month": "2026-11" },
        { "supplierId": "{{steps.erp.supplier.search.output.supplierId}} trailing" },
        earlier,
      )
    }),
    "ORCHESTRATION_INVALID_BINDING",
  )
  assert_eq(
    bq_reject_code(() => {
      validate_orchestration_step_contract(
        schema,
        { "month": "2026-11" },
        @json.null,
        earlier,
      )
    }),
    "INPUT_REQUIRED_input.supplierId",
  )
  assert_eq(
    bq_reject_code(() => {
      validate_orchestration_step_contract(
        schema,
        { "month": "2026-11", "extra": "x" },
        { "supplierId": "{{steps.erp.supplier.search.output.supplierId}}" },
        earlier,
      )
    }),
    "INPUT_UNEXPECTED_input.extra",
  )
  assert_eq(
    bq_reject_code(() => {
      validate_orchestration_step_contract(
        schema,
        { "month": "2026-11", "supplierId": "V-102" },
        { "supplierId": "{{steps.erp.supplier.search.output.supplierId}}" },
        earlier,
      )
    }),
    "ORCHESTRATION_INVALID_STEP",
  )
  assert_true(valid_binding_template("{{steps.erp.supplier.search.output.items[*].supplierId}}"))
  assert_true(!valid_binding_template("{{steps.erp.supplier.search.output.supplierId}} extra"))
  assert_true(!valid_binding_template("{{steps.erp.supplier.search.output.}}"))
  assert_eq(binding_template_step_id("{{steps.erp.supplier.search.output.supplierId}}"), Some("erp.supplier.search"))
}

///|
fn bq_supplier_note_write_interface() -> Json {
  let props : Map[String, Json] = Map([])
  props["supplierId"] = { "type": "string" }
  props["note"] = { "type": "string" }
  join(
    bq_iface(
      "erp.supplier.notePreview",
      "供应商备注变更预检",
      "erp.supplier.write",
      bq_schema(props, ["supplierId", "note"]),
      {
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
    ),
    { "action": Json::string("write") },
  )
}

///|
fn bq_write_agents() -> Array[Json] {
  [
    {
      "id": "agent.executor",
      "name": "执行 Agent",
      "scopes": ["erp.read", "erp.supplier.write"],
      "status": "active",
    },
  ]
}

///|
test "write intent maps to a preview step with resolved bindings and value inputs" {
  let interfaces = bq_supplier_interfaces()
  let write_interface = bq_supplier_note_write_interface()
  interfaces.push(write_interface)
  let result = semantic_interface_plan(
    "把 V-102 供应商备注改为每周三对账",
    interfaces,
    bq_write_agents(),
  )
  if result is { "handled": handled, "plan": plan, .. } {
    assert_eq(handled, Json::boolean(true))
    assert_eq(s(plan, "issue"), "")
    assert_eq(s(plan, "matchedWrite"), "erp.supplier.notePreview")
    let steps = arr(get(plan, "steps"))
    assert_eq(steps.length(), 2)
    assert_eq(s(steps[0], "interfaceId"), "erp.supplier.search")
    let write = steps[1]
    assert_eq(s(write, "interfaceId"), "erp.supplier.notePreview")
    assert_eq(s(write, "agentId"), "agent.executor")
    assert_eq(strings(get(write, "dependsOn")), ["erp.supplier.search"])
    assert_eq(
      s(get(write, "bindings"), "supplierId"),
      "{{steps.erp.supplier.search.output.supplierId}}",
    )
    assert_eq(s(get(write, "input"), "note"), "每周三对账")
    assert_eq(
      bq_reject_code(() => {
        validate_orchestration_step_contract(
          get(write_interface, "request_schema"),
          get(write, "input"),
          get(write, "bindings"),
          ["erp.supplier.search"],
        )
      }),
      "",
    )
    let resolved = resolve_orchestration_step_input(
      get(write, "input"),
      {
        "definitionVersion": 1,
        "dependsOn": ["erp.supplier.search"],
        "bindings": get(write, "bindings"),
      },
      { "0:erp.supplier.search": { "supplierId": "V-102" } },
    )
    assert_eq(s(resolved, "supplierId"), "V-102")
    assert_eq(s(resolved, "note"), "每周三对账")
  } else {
    fail("write semantic plan result shape mismatch")
  }

  let missing_value = semantic_interface_plan(
    "把 V-102 供应商备注整理一下",
    interfaces,
    bq_write_agents(),
  )
  assert_eq(get(missing_value, "handled"), Json::boolean(true))
  let missing_plan = get(missing_value, "plan")
  assert_eq(s(missing_plan, "issue"), "NEEDS_INPUT")
  assert_eq(
    s(missing_plan, "detail"),
    "VALUE_REQUIRED:erp.supplier.notePreview.note",
  )

  let missing_agent = semantic_interface_plan(
    "把 V-102 供应商备注改为每周三对账",
    interfaces,
    bq_agents(),
  )
  assert_eq(get(missing_agent, "handled"), Json::boolean(true))
  let agent_plan = get(missing_agent, "plan")
  assert_eq(s(agent_plan, "issue"), "AGENT_MISSING")
  assert_eq(s(agent_plan, "detail"), "erp.supplier.notePreview")
  assert_eq(s(agent_plan, "matchedWrite"), "erp.supplier.notePreview")
}
