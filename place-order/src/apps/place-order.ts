console.log(">>> App loading (place-order)")
import * as otel from "@opentelemetry/api"
import { app, InvocationContext } from "@azure/functions"
import axios from "axios"
import { logger } from "./logger.js"

const REPRICE_URL = process.env.REPRICE_URL ?? "http://localhost:7073/api/reprice"
const SB_QUEUE_NAME = process.env.SB_QUEUE_NAME ?? "orders"

export async function handler(message: unknown, context: InvocationContext): Promise<void> {
  const order = message as { id: string; items: { productId: string; price: number; qty: number }[]; total?: number }
  logger.info({ message: `place-order triggered`, data: { orderId: order.id }, base: {}, timestamp: new Date().toISOString() })
  context.log(`Triggered by SB message for order ${order.id}`)

  const tracer = otel.trace.getTracer(process.env.WEBSITE_SITE_NAME ?? "place-order")
  await tracer.startActiveSpan(
    "place-order",
    { kind: otel.SpanKind.CONSUMER, attributes: { "order.id": order.id, "messaging.source.name": SB_QUEUE_NAME } },
    otel.context.active(),
    async (span) => {
      try {
        const repriced = (await axios.post(REPRICE_URL, order)).data
        span.addEvent("re-priced before persist", { "order.total": repriced.total })
        context.log(`Final order persisted (mock):`, JSON.stringify(repriced))
      } catch (error: any) {
        span.recordException(error)
        span.setStatus({ code: otel.SpanStatusCode.ERROR, message: String(error) })
        throw error
      } finally {
        span.end()
      }
    }
  )
}

app.serviceBusQueue("place-order", {
  connection: "SERVICEBUS_CONNECTION",
  queueName: SB_QUEUE_NAME,
  handler,
})
console.log(">>> App loaded (place-order)")
