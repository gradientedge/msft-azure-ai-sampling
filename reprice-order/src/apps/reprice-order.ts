console.log(">>> App loading (reprice-order)")
import * as otel from "@opentelemetry/api"
import { app } from "@azure/functions"
import { logger } from "./logger.js"

const TAX_RATE = 0.2

app.http("reprice-order", {
  methods: ["POST"],
  authLevel: "anonymous",
  route: "reprice",
  handler: async (request, context) => {
    const order = (await request.json()) as { id: string; items: { productId: string; price: number; qty: number }[] }
    logger.info({ message: `reprice-order called`, data: { orderId: order.id }, base: {}, timestamp: new Date().toISOString() })
    context.log(`Header traceparent: "${request.headers.get("traceparent")}"`)

    const tracer = otel.trace.getTracer(process.env.WEBSITE_SITE_NAME ?? "reprice-order")
    return await tracer.startActiveSpan(
      "compute-total",
      { kind: otel.SpanKind.INTERNAL, attributes: { "order.id": order.id } },
      otel.context.active(),
      async (span) => {
        try {
          const subtotal = order.items.reduce((s, i) => s + i.price * i.qty, 0)
          const total = +(subtotal * (1 + TAX_RATE)).toFixed(2)
          span.setAttribute("order.subtotal", subtotal)
          span.setAttribute("order.total", total)
          return {
            status: 200,
            jsonBody: { ...order, subtotal, total, tax: TAX_RATE },
            headers: { traceparent: context.traceContext?.traceParent ?? "" },
          }
        } finally {
          span.end()
        }
      }
    )
  },
})
console.log(">>> App loaded (reprice-order)")
