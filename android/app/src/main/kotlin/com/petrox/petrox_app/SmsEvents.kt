package com.petrox.petrox_app

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

object SmsEvents {
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null

    fun attach(value: EventChannel.EventSink?) {
        sink = value
    }

    fun emit(value: Map<String, Any>) {
        main.post { sink?.success(value) }
    }
}

