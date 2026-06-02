console.log(">>> App loading (capture-order)")
import * as otel from "@opentelemetry/api"
import { app } from "@azure/functions"
import { ServiceBusClient } from "@azure/service-bus"
import { logger } from "./logger.js"

const SB_CONNECTION = process.env.SERVICEBUS_CONNECTION ?? ""
const SB_QUEUE_NAME = process.env.SB_QUEUE_NAME ?? "orders"

let sbClient: ServiceBusClient | undefined
function getSender() {
  if (!sbClient) sbClient = new ServiceBusClient(SB_CONNECTION)
  return sbClient.createSender(SB_QUEUE_NAME)
}

app.http("capture-order", {
  methods: ["POST"],
  authLevel: "anonymous",
  route: "capture",
  handler: async (request, context) => {
    const order = (await request.json()) as { id: string; total: number }
    logger.info({ message: `capture-order called`, data: { orderId: order.id }, base: {}, timestamp: new Date().toISOString() })
    context.log(`Header traceparent: "${request.headers.get("traceparent")}"`)

    const tracer = otel.trace.getTracer(process.env.WEBSITE_SITE_NAME ?? "capture-order")
    return await tracer.startActiveSpan(
      "publish-order",
      { kind: otel.SpanKind.PRODUCER, attributes: { "order.id": order.id, "messaging.destination.name": SB_QUEUE_NAME } },
      otel.context.active(),
      async (span) => {
        const sender = getSender()
        try {
          await sender.sendMessages({
            body: order,
            contentType: "application/json",
            applicationProperties: {
              traceparent: context.traceContext?.traceParent ?? "",
            },
          })
          return {
            status: 202,
            jsonBody: { captured: true, orderId: order.id, queue: SB_QUEUE_NAME },
            headers: { traceparent: context.traceContext?.traceParent ?? "" },
          }
        } catch (error: any) {
          span.recordException(error)
          span.setStatus({ code: otel.SpanStatusCode.ERROR, message: String(error) })
          return {
            status: 500,
            jsonBody: { error: String(error?.message ?? error) },
          }
        } finally {
          await sender.close()
          span.end()
        }
      }
    )
  },
})
console.log(">>> App loaded (capture-order)")
