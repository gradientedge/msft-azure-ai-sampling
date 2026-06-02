console.log(">>> App loading (get-product)")
import * as otel from "@opentelemetry/api"
import { app } from "@azure/functions"
import { logger } from "./logger.js"

app.http("get-product", {
  methods: ["GET"],
  authLevel: "anonymous",
  route: "product/{id}",
  handler: async (request, context) => {
    const id = request.params.id
    logger.info({ message: `get-product called`, data: { id }, base: {}, timestamp: new Date().toISOString() })
    context.log(`Header traceparent: "${request.headers.get("traceparent")}"`)
    context.log(`Context traceparent: "${context.traceContext?.traceParent}"`)

    const tracer = otel.trace.getTracer(process.env.WEBSITE_SITE_NAME ?? "get-product")
    return await tracer.startActiveSpan(
      "fetch-product",
      { kind: otel.SpanKind.INTERNAL, attributes: { "product.id": id } },
      otel.context.active(),
      async (span) => {
        try {
          const product = { id, name: `Mock Product ${id}`, price: 19.99 }
          span.setAttribute("product.name", product.name)
          span.setAttribute("product.price", product.price)
          return {
            status: 200,
            jsonBody: product,
            headers: { traceparent: context.traceContext?.traceParent ?? "" },
          }
        } finally {
          span.end()
        }
      }
    )
  },
})
console.log(">>> App loaded (get-product)")
