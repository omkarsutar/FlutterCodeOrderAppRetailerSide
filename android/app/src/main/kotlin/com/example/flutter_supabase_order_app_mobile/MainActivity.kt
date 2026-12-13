package com.yourorder.retailer

import android.content.Intent
import android.app.NotificationManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.yourorder.retailer/app_badge"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "updateBadge" -> {
                    val count = call.argument<Int>("count") ?: 0
                    sendBadgeBroadcast(count)
                    result.success(null)
                }
                "cancelNotification" -> {
                    val tag = call.argument<String>("tag")
                    if (tag.isNullOrEmpty()) {
                        result.error(
                            "invalid_tag",
                            "A notification tag is required.",
                            null
                        )
                        return@setMethodCallHandler
                    }
                    cancelNotification(tag)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun cancelNotification(tag: String) {
        val notificationManager =
            getSystemService(NOTIFICATION_SERVICE) as NotificationManager

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val activeNotification = notificationManager.activeNotifications
                .firstOrNull { it.tag == tag }
            if (activeNotification != null) {
                notificationManager.cancel(activeNotification.tag, activeNotification.id)
                return
            }
        }

        notificationManager.cancel(tag, 0)
    }

    private fun sendBadgeBroadcast(count: Int) {
        val packageName = applicationContext.packageName
        val launcherClassName = "$packageName.MainActivity"

        sendBroadcast(
            Intent("android.intent.action.BADGE_COUNT_UPDATE").apply {
                putExtra("badge_count", count)
                putExtra("badge_count_package_name", packageName)
                putExtra("badge_count_class_name", launcherClassName)
            }
        )

        sendBroadcast(
            Intent("android.intent.action.APPLICATION_MESSAGE_UPDATE").apply {
                putExtra("packageName", packageName)
                putExtra(
                    "android.intent.extra.application_message",
                    "$packageName/$launcherClassName"
                )
                putExtra(
                    "android.intent.extra.application_message_text",
                    if (count == 0) "" else count.toString()
                )
            }
        )
    }
}
