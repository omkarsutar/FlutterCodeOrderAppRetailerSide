import { createClient } from "npm:@supabase/supabase-js@2";

type NotificationEvent = {
  event_id: string;
  po_id: string;
  event_type: string;
  attempt_count: number;
};

type PurchaseOrderDetails = {
  po_id: string;
  po_shop_id_label: string | null;
  po_route_id_label: string | null;
};

type ServiceAccount = {
  client_email: string;
  private_key: string;
  project_id: string;
};

type FcmErrorBody = {
  error?: {
    message?: string;
    details?: Array<{ errorCode?: string }>;
  };
};

const maxAttempts = 5;
const claimLimit = 25;

function purchaseOrderNotificationContent(
  poId: string,
  shopName: string | null,
  routeName: string | null,
): {
  title: string;
  body: string;
} {
  const shop = shopName?.trim() || "Unknown shop";
  const route = routeName?.trim() || "Unknown route";
  return {
    title: `New purchase order #${poId.slice(0, 8).toUpperCase()}`,
    body: `Shop: ${shop} • Route: ${route}`,
  };
}

async function loadPurchaseOrderDetails(
  client: ReturnType<typeof createClient>,
  events: NotificationEvent[],
): Promise<Map<string, PurchaseOrderDetails>> {
  const poIds = [...new Set(events.map((event) => event.po_id))];
  const { data, error } = await client
    .from("view_purchase_orders")
    .select("po_id, po_shop_id_label, po_route_id_label")
    .in("po_id", poIds);

  if (error) {
    throw new Error(`Could not load purchase-order details: ${error.message}`);
  }

  return new Map(
    ((data ?? []) as PurchaseOrderDetails[]).map((order) => [
      order.po_id,
      order,
    ] as const),
  );
}

function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) {
    throw new Error(`Missing required environment variable: ${name}`);
  }
  return value;
}

function jsonResponse(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function secureEquals(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  let difference = 0;
  for (let index = 0; index < left.length; index += 1) {
    difference |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return difference === 0;
}

function base64Url(value: string | Uint8Array): string {
  const bytes = typeof value === "string"
    ? new TextEncoder().encode(value)
    : value;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/=+$/, "");
}

function decodePrivateKey(pem: string): Uint8Array {
  const base64 = pem
    .replace(/\\n/g, "\n")
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s/g, "");
  const binary = atob(base64);
  return Uint8Array.from(binary, (character) => character.charCodeAt(0));
}

async function getFcmAccessToken(
  serviceAccount: ServiceAccount,
): Promise<string> {
  const issuedAt = Math.floor(Date.now() / 1000);
  const header = base64Url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = base64Url(JSON.stringify({
    iss: serviceAccount.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: issuedAt,
    exp: issuedAt + 3600,
  }));
  const unsignedToken = `${header}.${claims}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    decodePrivateKey(serviceAccount.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = new Uint8Array(
    await crypto.subtle.sign(
      "RSASSA-PKCS1-v1_5",
      key,
      new TextEncoder().encode(unsignedToken),
    ),
  );
  const assertion = `${unsignedToken}.${base64Url(signature)}`;
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const result = await response.json();
  if (!response.ok || typeof result.access_token !== "string") {
    throw new Error(
      `Google OAuth token request failed (${response.status}): ${
        JSON.stringify(result)
      }`,
    );
  }
  return result.access_token;
}

async function sendFcmMessage(
  projectId: string,
  accessToken: string,
  token: string,
  poId: string,
  shopName: string | null,
  routeName: string | null,
): Promise<{ invalidToken: boolean; error?: string }> {
  const notification = purchaseOrderNotificationContent(
    poId,
    shopName,
    routeName,
  );
  const response = await fetch(
    `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`,
    {
      method: "POST",
      headers: {
        authorization: `Bearer ${accessToken}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        message: {
          token,
          notification: {
            title: notification.title,
            body: notification.body,
          },
          data: {
            event_type: "purchase_order_confirmed",
            po_id: poId,
          },
          android: {
            priority: "HIGH",
            notification: { channel_id: "purchase_orders", tag: poId },
          },
        },
      }),
    },
  );

  if (response.ok) return { invalidToken: false };

  const body = await response.json().catch(() => null) as FcmErrorBody | null;
  const invalidToken = body?.error?.details?.some(
    (detail) => detail.errorCode === "UNREGISTERED",
  ) ?? false;
  return {
    invalidToken,
    error: `FCM request failed (${response.status}): ${
      body?.error?.message ?? "Unknown FCM error"
    }`,
  };
}

async function updateEvent(
  client: ReturnType<typeof createClient>,
  event: NotificationEvent,
  errors: string[],
): Promise<void> {
  const sent = errors.length === 0;
  const status = sent
    ? "sent"
    : event.attempt_count >= maxAttempts
    ? "failed"
    : "pending";
  const { error } = await client
    .from("purchase_order_notification_outbox")
    .update({
      delivery_status: status,
      attempt_count: event.attempt_count,
      last_error: sent ? null : errors.join("; ").slice(0, 4000),
      locked_at: null,
      processed_at: sent ? new Date().toISOString() : null,
    })
    .eq("event_id", event.event_id);

  if (error) {
    throw new Error(
      `Could not update notification event ${event.event_id}: ${error.message}`,
    );
  }
}

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return jsonResponse(405, { error: "Method not allowed" });
  }

  let webhookSecret: string;
  try {
    webhookSecret = requiredEnv("PURCHASE_ORDER_WEBHOOK_SECRET");
  } catch (error) {
    console.error(error);
    return jsonResponse(500, { error: "Function is not configured" });
  }

  const suppliedSecret = request.headers.get("x-purchase-order-secret") ?? "";
  if (!secureEquals(suppliedSecret, webhookSecret)) {
    return jsonResponse(401, { error: "Unauthorized" });
  }

  try {
    const serviceAccount = JSON.parse(
      requiredEnv("FIREBASE_SERVICE_ACCOUNT_JSON"),
    ) as ServiceAccount;
    if (
      !serviceAccount.client_email ||
      !serviceAccount.private_key ||
      !serviceAccount.project_id
    ) {
      throw new Error("Firebase service-account JSON is missing required fields");
    }

    const client = createClient(
      requiredEnv("SUPABASE_URL"),
      requiredEnv("SUPABASE_SERVICE_ROLE_KEY"),
      { auth: { persistSession: false, autoRefreshToken: false } },
    );
    const { data: events, error: claimError } = await client.rpc(
      "claim_purchase_order_notifications",
      { p_limit: claimLimit },
    );
    if (claimError) {
      throw new Error(`Could not claim notification events: ${claimError.message}`);
    }

    const claimedEvents = (events ?? []) as NotificationEvent[];
    if (claimedEvents.length === 0) {
      return jsonResponse(200, { claimed: 0, sent: 0, retried: 0, failed: 0 });
    }

    const purchaseOrdersById = await loadPurchaseOrderDetails(
      client,
      claimedEvents,
    );

    const { data: users, error: usersError } = await client
      .from("users")
      .select("user_id, rbac_roles!inner(role_name)")
      .in("rbac_roles.role_name", ["admin", "salesperson"])
      .eq("is_active", true);
    if (usersError) {
      throw new Error(`Could not load notification recipients: ${usersError.message}`);
    }

    const userIds = [...new Set((users ?? []).map((user) => user.user_id))];
    if (userIds.length > 0) {
      const notificationRows = claimedEvents.flatMap((event) => {
        const order = purchaseOrdersById.get(event.po_id);
        const content = purchaseOrderNotificationContent(
          event.po_id,
          order?.po_shop_id_label ?? null,
          order?.po_route_id_label ?? null,
        );
        return userIds.map((userId) => ({
          user_id: userId,
          event_id: event.event_id,
          po_id: event.po_id,
          event_type: event.event_type,
          title: content.title,
          body: content.body,
        }));
      });
      const { error: notificationsError } = await client
        .from("user_notifications")
        .upsert(notificationRows, {
          onConflict: "user_id,event_id",
          ignoreDuplicates: true,
        });
      if (notificationsError) {
        throw new Error(
          `Could not save in-app notifications: ${notificationsError.message}`,
        );
      }
    }

    let tokens: string[] = [];
    if (userIds.length > 0) {
      const { data: devices, error: devicesError } = await client
        .from("user_device_tokens")
        .select("fcm_token")
        .in("user_id", userIds);
      if (devicesError) {
        throw new Error(`Could not load device tokens: ${devicesError.message}`);
      }
      tokens = (devices ?? []).map((device) => device.fcm_token as string);
    }

    if (tokens.length === 0) {
      for (const event of claimedEvents) {
        const { error } = await client
          .from("purchase_order_notification_outbox")
          .update({
            delivery_status: "pending",
            attempt_count: Math.max(event.attempt_count - 1, 0),
            last_error: "No eligible device tokens are registered.",
            locked_at: null,
            processed_at: null,
          })
          .eq("event_id", event.event_id);

        if (error) {
          throw new Error(
            `Could not release notification event ${event.event_id}: ${error.message}`,
          );
        }
      }

      return jsonResponse(200, {
        claimed: claimedEvents.length,
        sent: 0,
        retried: claimedEvents.length,
        failed: 0,
      });
    }

    const accessToken = await getFcmAccessToken(serviceAccount);
    let sent = 0;
    let retried = 0;
    let failed = 0;

    for (const event of claimedEvents) {
      const eventErrors: string[] = [];
      for (let offset = 0; offset < tokens.length; offset += 50) {
        const batch = tokens.slice(offset, offset + 50);
        const results = await Promise.all(
          batch.map(async (token) => ({
            token,
            result: await sendFcmMessage(
              serviceAccount.project_id,
              accessToken,
              token,
              event.po_id,
              purchaseOrdersById.get(event.po_id)?.po_shop_id_label ?? null,
              purchaseOrdersById.get(event.po_id)?.po_route_id_label ?? null,
            ),
          })),
        );

        for (const { token, result } of results) {
          if (result.invalidToken) {
            const { error } = await client
              .from("user_device_tokens")
              .delete()
              .eq("fcm_token", token);
            if (error) eventErrors.push(`Could not remove stale token: ${error.message}`);
          } else if (result.error) {
            eventErrors.push(result.error);
          }
        }
      }

      await updateEvent(client, event, eventErrors);
      if (eventErrors.length === 0) {
        sent += 1;
      } else if (event.attempt_count >= maxAttempts) {
        failed += 1;
      } else {
        retried += 1;
      }
    }

    return jsonResponse(200, {
      claimed: claimedEvents.length,
      sent,
      retried,
      failed,
    });
  } catch (error) {
    console.error("Purchase-order notification processing failed:", error);
    return jsonResponse(500, {
      error: error instanceof Error ? error.message : "Unexpected error",
    });
  }
});
