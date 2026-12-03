package com.petrox.petrox_app

object NativeNode {
    init {
        System.loadLibrary("node")
        System.loadLibrary("message_node")
    }

    /** Blocks on the Node event loop; call once on a worker in :whatsapp. */
    external fun start(arguments: Array<String>, environment: Array<String>): Int
}

