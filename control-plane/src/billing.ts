// Stripe billing (test mode). Each tenant maps to a Stripe customer and a metered subscription. Monthly
// usage from the CQRS read model is reported to Stripe as usage records. Billing is optional: with no
// STRIPE_SECRET_KEY the endpoints return 503 so the rest of the platform still runs.
import Stripe from 'stripe';

const key = process.env.STRIPE_SECRET_KEY;
export const stripe = key ? new Stripe(key) : null;
export const stripeEnabled = (): boolean => stripe !== null;

export async function ensureCustomer(name: string, email: string): Promise<string> {
  if (!stripe) throw new Error('billing disabled');
  const c = await stripe.customers.create({ name, email });
  return c.id;
}

export async function startSubscription(customerId: string, priceId: string): Promise<string> {
  if (!stripe) throw new Error('billing disabled');
  const sub = await stripe.subscriptions.create({
    customer: customerId,
    items: [{ price: priceId }],
    payment_behavior: 'default_incomplete',
  });
  return sub.id;
}

// Report a tenant's monthly usage to Stripe (metered billing) via the meter events API.
export async function reportUsage(customerId: string, meter: string, value: number): Promise<void> {
  if (!stripe) throw new Error('billing disabled');
  await stripe.billing.meterEvents.create({
    event_name: meter,
    payload: { stripe_customer_id: customerId, value: String(value) },
  });
}
