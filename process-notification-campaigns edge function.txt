import { createClient } from "npm:@supabase/supabase-js@2";

type Campaign = {
  campaign_id: string;
  title: string;
  body: string;
  campaign_type: "delivery_reminder" | "offer";
  route_id: string;
  destination_type:
    | "default"
    | "products"
    | "category"
    | "product"
    | "notification_history";
  destination_value: string | null;
};

type FcmErrorBody = {
  error?: {
    message?: string;
    details?: Array<{ errorCode?: string }>;
  };
};

type ServiceAccount = {
  client_email: string;
  private_key: string;
  project_id: string;
};

type PushResult = {
  invalidToken: boolean;
  error?: string;
};

const campaignLimit = 10;
const maxDeliveryAttempts = 5;

function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) {
    throw new Error(`Missing required environment variable: ${name}`);
  }
  return value;
}

function response(status: number, body: Record<string, unknown>): Response {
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
  const unsignedToken = [
    base64Url(JSON.stringify({ alg: "RS256", typ: "JWT" })),
    base64Url(JSON.stringify({
      iss: serviceAccount.client_email,
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: "https://oauth2.googleapis.com/token",
      iat: issuedAt,
      exp: issuedAt + 3600,
    })),
  ].join(".");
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
  const tokenResponse = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const tokenData = await tokenResponse.json();
  if (!tokenResponse.ok || typeof tokenData.access_token !== "string") {
    throw new Error(
      `Google OAuth token request failed (${tokenResponse.status}): ${
        JSON.stringify(tokenData)
      }`,
    );
  }
  return tokenData.access_token;
}

async function sendPush(
  projectId: string,
  accessToken: string,
  token: string,
  campaign: Campaign,
): Promise<PushResult> {
  const result = await fetch(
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
            title: campaign.title,
            body: campaign.body,
          },
          data: {
            notification_type: campaign.campaign_type,
            campaign_id: campaign.campaign_id,
            route_id: campaign.route_id,
            destination_type: campaign.destination_type,
            destination_value: campaign.destination_value ?? "",
            title: campaign.title,
            body: campaign.body,
          },
          android: {
            priority: "HIGH",
            notification: {
              channel_id: "retailer_announcements",
              icon: "ic_notification",
              color: "#143D8D",
              tag: campaign.campaign_id,
            },
          },
        },
      }),
    },
  );

  if (result.ok) return { invalidToken: false };

  const errorBody = await result.json().catch(() => null) as
    | FcmErrorBody
    | null;
  const invalidToken = errorBody?.error?.details?.some(
    (detail) => detail.errorCode === "UNREGISTERED",
  ) ?? false;
  return {
    invalidToken,
    error: `FCM request failed (${result.status}): ${
      errorBody?.error?.message ?? "Unknown FCM error"
    }`,
  };
}

async function updateCampaign(
  client: ReturnType<typeof createClient>,
  campaignId: string,
  values: Record<string, unknown>,
): Promise<void> {
  const { error } = await client
    .from("notification_campaigns")
    .update(values)
    .eq("campaign_id", campaignId);
  if (error) {
    throw new Error(`Could not update campaign ${campaignId}: ${error.message}`);
  }
}

async function failCampaign(
  client: ReturnType<typeof createClient>,
  campaign: Campaign,
  reason: string,
): Promise<void> {
  await updateCampaign(client, campaign.campaign_id, {
    status: "failed",
    last_error: reason.slice(0, 4000),
    completed_at: new Date().toISOString(),
    locked_at: null,
  });
}

async function getEligibleTokens(
  client: ReturnType<typeof createClient>,
  campaign: Campaign,
): Promise<Array<{ user_id: string; fcm_token: string }>> {
  const { data: route, error: routeError } = await client
    .from("routes")
    .select("route_id")
    .eq("route_id", campaign.route_id)
    .eq("is_active", true)
    .maybeSingle();
  if (routeError) {
    throw new Error(`Could not check campaign route: ${routeError.message}`);
  }
  if (!route) return [];

  const { data: targets, error: targetsError } = await client
    .from("notification_campaign_shops")
    .select("shop_id")
    .eq("campaign_id", campaign.campaign_id);
  if (targetsError) {
    throw new Error(`Could not load campaign shops: ${targetsError.message}`);
  }
  const targetShopIds = [...new Set((targets ?? []).map((row) => row.shop_id))];
  if (targetShopIds.length === 0) return [];

  const { data: shops, error: shopsError } = await client
    .from("shops")
    .select("shop_id")
    .in("shop_id", targetShopIds)
    .eq("is_active", true);
  if (shopsError) {
    throw new Error(`Could not check active shops: ${shopsError.message}`);
  }
  const activeShopIds = (shops ?? []).map((shop) => shop.shop_id);
  if (activeShopIds.length === 0) return [];

  const { data: routeLinks, error: routeLinksError } = await client
    .from("route_shop_links")
    .select("shop_id")
    .eq("route_id", campaign.route_id)
    .in("shop_id", activeShopIds);
  if (routeLinksError) {
    throw new Error(`Could not verify route shops: ${routeLinksError.message}`);
  }
  const eligibleShopIds = [
    ...new Set((routeLinks ?? []).map((link) => link.shop_id)),
  ];
  if (eligibleShopIds.length === 0) return [];

  const { data: retailerRole, error: roleError } = await client
    .from("rbac_roles")
    .select("role_id")
    .eq("role_name", "retailer")
    .eq("is_active", true)
    .maybeSingle();
  if (roleError) {
    throw new Error(`Could not load retailer role: ${roleError.message}`);
  }
  if (!retailerRole) return [];

  const { data: links, error: linksError } = await client
    .from("retailer_shop_link")
    .select("user_id")
    .in("shop_id", eligibleShopIds);
  if (linksError) {
    throw new Error(`Could not load retailer shop links: ${linksError.message}`);
  }
  const linkedUserIds = [
    ...new Set((links ?? []).map((link) => link.user_id)),
  ];
  if (linkedUserIds.length === 0) return [];

  const { data: users, error: usersError } = await client
    .from("users")
    .select("user_id")
    .in("user_id", linkedUserIds)
    .eq("role_id", retailerRole.role_id)
    .eq("is_active", true);
  if (usersError) {
    throw new Error(`Could not load active retailers: ${usersError.message}`);
  }
  const userIds = [...new Set((users ?? []).map((user) => user.user_id))];
  if (userIds.length === 0) return [];

  const { data: devices, error: devicesError } = await client
    .from("user_device_tokens")
    .select("user_id, fcm_token")
    .in("user_id", userIds);
  if (devicesError) {
    throw new Error(`Could not load retailer device tokens: ${devicesError.message}`);
  }

  const uniqueDevices = new Map(
    (devices ?? []).map((device) => [
      device.fcm_token,
      { user_id: device.user_id, fcm_token: device.fcm_token },
    ] as const),
  );
  return [...uniqueDevices.values()];
}

async function processCampaign(
  client: ReturnType<typeof createClient>,
  campaign: Campaign,
  serviceAccount: ServiceAccount,
): Promise<{ sent: number; retried: number; failed: number }> {
  const devices = await getEligibleTokens(client, campaign);
  if (devices.length === 0) {
    await failCampaign(
      client,
      campaign,
      "No active retailer device tokens were found for the selected shops.",
    );
    return { sent: 0, retried: 0, failed: 1 };
  }

  const { error: saveDeliveriesError } = await client
    .from("notification_campaign_deliveries")
    .upsert(
      devices.map((device) => ({
        campaign_id: campaign.campaign_id,
        user_id: device.user_id,
        fcm_token: device.fcm_token,
      })),
      {
        onConflict: "campaign_id,fcm_token",
        ignoreDuplicates: true,
      },
    );
  if (saveDeliveriesError) {
    throw new Error(
      `Could not persist campaign recipients: ${saveDeliveriesError.message}`,
    );
  }

  const currentTokens = new Set(devices.map((device) => device.fcm_token));
  const { data: pendingDeliveries, error: pendingError } = await client
    .from("notification_campaign_deliveries")
    .select("delivery_id, fcm_token, attempt_count")
    .eq("campaign_id", campaign.campaign_id)
    .eq("status", "pending");
  if (pendingError) {
    throw new Error(`Could not load pending deliveries: ${pendingError.message}`);
  }

  const activePending = (pendingDeliveries ?? []).filter((delivery) =>
    currentTokens.has(delivery.fcm_token)
  );
  const noLongerEligible = (pendingDeliveries ?? []).filter((delivery) =>
    !currentTokens.has(delivery.fcm_token)
  );

  for (const delivery of noLongerEligible) {
    const { error } = await client
      .from("notification_campaign_deliveries")
      .update({
        status: "failed",
        last_error: "Recipient is no longer an active retailer for a selected shop.",
      })
      .eq("delivery_id", delivery.delivery_id);
    if (error) {
      throw new Error(`Could not close ineligible delivery: ${error.message}`);
    }
  }

  const accessToken = await (
    activePending.length > 0
      ? getFcmAccessToken(serviceAccount)
      : Promise.resolve("")
  );
  for (let offset = 0; offset < activePending.length; offset += 50) {
    const batch = activePending.slice(offset, offset + 50);
    const results = await Promise.all(
      batch.map(async (delivery) => {
        const nextAttempt = delivery.attempt_count + 1;
        try {
          const result = await sendPush(
            serviceAccount.project_id,
            accessToken,
            delivery.fcm_token,
            campaign,
          );
          return { delivery, nextAttempt, result };
        } catch (error) {
          return {
            delivery,
            nextAttempt,
            result: {
              invalidToken: false,
              error: error instanceof Error ? error.message : String(error),
            },
          };
        }
      }),
    );

    for (const { delivery, nextAttempt, result } of results) {
      const succeeded = result.error === undefined;
      const terminalFailure =
        result.invalidToken || nextAttempt >= maxDeliveryAttempts;
      const { error: updateError } = await client
        .from("notification_campaign_deliveries")
        .update({
          status: succeeded ? "sent" : terminalFailure ? "failed" : "pending",
          attempt_count: nextAttempt,
          last_error: result.error ?? null,
          delivered_at: succeeded ? new Date().toISOString() : null,
        })
        .eq("delivery_id", delivery.delivery_id);
      if (updateError) {
        throw new Error(`Could not update delivery status: ${updateError.message}`);
      }

      if (result.invalidToken) {
        const { error } = await client
          .from("user_device_tokens")
          .delete()
          .eq("fcm_token", delivery.fcm_token);
        if (error) {
          throw new Error(`Could not remove stale device token: ${error.message}`);
        }
      }
    }
  }

  const { data: allDeliveries, error: allDeliveriesError } = await client
    .from("notification_campaign_deliveries")
    .select("status")
    .eq("campaign_id", campaign.campaign_id);
  if (allDeliveriesError) {
    throw new Error(`Could not summarize campaign deliveries: ${allDeliveriesError.message}`);
  }

  const sent = (allDeliveries ?? []).filter((item) => item.status === "sent").length;
  const failed = (allDeliveries ?? []).filter((item) => item.status === "failed").length;
  const retried = (allDeliveries ?? []).filter((item) => item.status === "pending").length;

  await updateCampaign(client, campaign.campaign_id, {
    status: retried > 0
      ? "processing"
      : sent === 0
      ? "failed"
      : failed > 0
      ? "partially_sent"
      : "sent",
    last_error: failed > 0
      ? `${failed} recipient device(s) could not be reached.`
      : null,
    completed_at: retried > 0 ? null : new Date().toISOString(),
    locked_at: retried > 0 ? new Date().toISOString() : null,
  });

  return { sent, retried, failed };
}

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return response(405, { error: "Method not allowed" });
  }

  let dispatchSecret: string;
  try {
    dispatchSecret = requiredEnv("NOTIFICATION_CAMPAIGN_DISPATCH_SECRET");
  } catch (error) {
    console.error(error);
    return response(500, { error: "Function is not configured" });
  }

  const suppliedSecret =
    request.headers.get("x-notification-campaign-secret") ?? "";
  if (!secureEquals(suppliedSecret, dispatchSecret)) {
    return response(401, { error: "Unauthorized" });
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
    const { data: campaigns, error: claimError } = await client.rpc(
      "claim_due_notification_campaigns",
      { p_limit: campaignLimit },
    );
    if (claimError) {
      throw new Error(`Could not claim due campaigns: ${claimError.message}`);
    }

    const claimed = (campaigns ?? []) as Campaign[];
    let sent = 0;
    let retried = 0;
    let failed = 0;
    for (const campaign of claimed) {
      const result = await processCampaign(client, campaign, serviceAccount);
      sent += result.sent;
      retried += result.retried;
      failed += result.failed;
    }

    return response(200, {
      claimed: claimed.length,
      sent,
      retried,
      failed,
    });
  } catch (error) {
    console.error("Notification campaign processing failed:", error);
    return response(500, {
      error: error instanceof Error ? error.message : "Unexpected error",
    });
  }
});