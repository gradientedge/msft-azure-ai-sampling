console.log(">>> App loading (get-order)")
import * as otel from "@opentelemetry/api"
import { app } from "@azure/functions"
import axios from "axios"
import { logger } from "./logger.js"

const GET_PRODUCT_URL = process.env.GET_PRODUCT_URL ?? "http://localhost:7072/api/product"
const REPRICE_URL = process.env.REPRICE_URL ?? "http://localhost:7073/api/reprice"
const CAPTURE_URL = process.env.CAPTURE_URL ?? "http://localhost:7074/api/capture"

app.http("get-order", {
  methods: ["GET"],
  authLevel: "anonymous",
  route: "order/{id}",
  handler: async (request, context) => {
    const orderId = request.params.id
    logger.info({ message: `get-order called`, data: { orderId }, base: {}, timestamp: new Date().toISOString() })
    context.log(`Header traceparent: "${request.headers.get("traceparent")}"`)
    context.log(`Context traceparent: "${context.traceContext?.traceParent}"`)

    const tracer = otel.trace.getTracer(process.env.WEBSITE_SITE_NAME ?? "get-order")
    return await tracer.startActiveSpan(
      "build-order",
      { kind: otel.SpanKind.SERVER, attributes: { "order.id": orderId } },
      otel.context.active(),
      async (span) => {
        try {
          const productIds = ["p-100", "p-200"]
          const products = await Promise.all(
            productIds.map(async (pid) => {
              const r = await axios.get(`${GET_PRODUCT_URL}/${pid}`)
              return r.data as { id: string; name: string; price: number }
            })
          )

          const order = {
            id: orderId,
            items: products.map((p) => ({ productId: p.id, price: p.price, qty: 1 })),
          }

          const repriced = (await axios.post(REPRICE_URL, order)).data
          const captureResult = (await axios.post(CAPTURE_URL, repriced)).data

          return {
            status: 200,
            jsonBody: { order: repriced, capture: captureResult },
            headers: { traceparent: context.traceContext?.traceParent ?? "" },
          }
        } catch (error: any) {
          span.recordException(error)
          span.setStatus({ code: otel.SpanStatusCode.ERROR, message: String(error) })
          return {
            status: 500,
            jsonBody: { error: String(error?.message ?? error) },
            headers: { traceparent: context.traceContext?.traceParent ?? "" },
          }
        } finally {
          span.end()
        }
      }
    )
  },
})
console.log(">>> App loaded (get-order)")
