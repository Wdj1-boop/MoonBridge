// Optional OpenAI-compatible inference. This endpoint can suggest a form, never issue a command.

///|
async fn propose(req : @http.RequestHeader, input : Json) -> Json {
  let a = transaction(() => authenticate(req))
  console_only(a)
  let design = flag(input, "design")
  if design {
    need(a, "catalog")
  } else {
    need(a, s(input, "capability"))
  }
  let prompt = required(input, "question", limit=3000)
  let d = definition(s(input, "capability"))
  let spec = get(d, "spec")
  let codes = metric_codes(spec).filter(code => {
    metric_allowed(a, s(d, "code"), code)
  })
  let current = str(
    db("select to_jsonb(to_char(now() at time zone 'Asia/Shanghai','YYYY-MM'))"),
  )
  let previous = str(
    db(
      "select to_jsonb(to_char((now() at time zone 'Asia/Shanghai')-interval '1 month','YYYY-MM'))",
    ),
  )
  let mut mode = "rules"
  let mut draft = @json.null
  let mut reason = ""
  let permitted = env("MB_MODEL_ENABLED") == "true" &&
    flag(input, "allowModel") &&
    allowed(a, "model")
  if permitted {
    let instructions = if design {
      "根据脱敏字段说明生成与如下示例同结构的只读查询 spec JSON，risk 必须 R1，只能使用已登记数据源，不得包含代码。" +
      spec.stringify()
    } else {
      "只输出 JSON 对象，包含 month (YYYY-MM) 和 metrics (从给出的列表选择)，若有不支持的约束必须返回 unsupported:true。不要推断未说明的指标。当前月份 " +
      current +
      "，指标 " +
      @json.to_json(codes).stringify()
    }
    draft = try {
      let res = post(env("MB_MODEL_URL"), env("MB_MODEL_TOKEN"), {
        "model": env("MB_MODEL_NAME"),
        "temperature": 0,
        "messages": [
          { "role": "system", "content": instructions },
          { "role": "user", "content": prompt },
        ],
      })
      let choices = arr(get(res, "choices"))
      check(!choices.is_empty(), 502, "MODEL_RESPONSE")
      let parsed = @json.parse(
        s(get(choices[0], "message"), "content"),
        reject_duplicate_keys=true,
      )
      if design {
        validate_spec(parsed)
      } else {
        exact(parsed, ["month", "metrics", "unsupported"])
        check(
          valid_month(s(parsed, "month")) &&
          !strings(get(parsed, "metrics")).is_empty() &&
          !strings(get(parsed, "metrics")).iter().any(x => !codes.contains(x)),
          422,
          "MODEL_INVALID",
        )
      }
      mode = "model"
      parsed
    } catch {
      _ => {
        mode = "fallback"
        @json.null
      }
    }
  }
  if !design {
    if [
        "同比", "环比", "排除", "除外", "成本", "净利", "换算", "每天",
        "季度", "去年", "不要", "不含",
      ]
      .iter()
      .any(x => prompt.contains(x)) ||
      flag(draft, "unsupported") {
      reason = "UNSUPPORTED_FILTER"
    }
    if draft == @json.null {
      let metrics : Array[String] = []
      for m in codes {
        if (m == "order_count" && prompt.contains("订单")) ||
          (m == "shipment_count" && prompt.contains("出货")) ||
          (m == "posted_gross_profit" && prompt.contains("毛利")) ||
          (m == "purchase_count" && prompt.contains("采购")) {
          metrics.push(m)
        }
      }
      let month = if prompt.contains("上月") || prompt.contains("上个月") {
        previous
      } else if prompt.contains("本月") {
        current
      } else {
        ""
      }
      if month == "" || metrics.is_empty() {
        reason = "NEEDS_INPUT"
      }
      draft = { "metrics": metrics, "month": month }
    }
    if reason != "" {
      draft = @json.null
    }
  }
  let fresh = actor("id", s(a, "id"))
  check(n(fresh, "epoch") == n(a, "epoch"), 403, "AUTH_CHANGED")
  event(s(a, "subject"), s(d, "code"), "suggest", details={
    "mode": mode,
    "design": design,
    "reason": reason,
  })
  {
    "draft": draft,
    "mode": mode,
    "issue": reason,
    "confirmationRequired": true,
  }
}
