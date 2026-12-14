package com.lucasmoreau.kaona.store

import android.app.Activity
import android.content.Context
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import com.lucasmoreau.kaona.BuildConfig
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.Prefs
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Kaona Pro on Google Play: one purchase, no subscription - the same product
 * identifier as on the App Store. Bought, restored and acknowledged here; the
 * rest of the app only asks [isPro].
 *
 * Debug builds are unlocked, as on the iPhone, unless "Simulate the free
 * version" is on in Settings.
 */
object Store {
    const val PRO_ID = "com.lucasmoreau.kaona.pro"

    private val pro = MutableStateFlow(false)
    val isPro: StateFlow<Boolean> get() = pro
    private val priceState = MutableStateFlow<String?>(null)
    /** Kaona Pro's price as Google Play formats it for this account, null until known. */
    val price: StateFlow<String?> get() = priceState
    private val statusState = MutableStateFlow<String?>(null)
    /** Why buying cannot happen right now, for the Pro screen. */
    val status: StateFlow<String?> get() = statusState

    private var client: BillingClient? = null
    private var details: ProductDetails? = null
    private var owned = false

    val simulatesFree: Boolean get() = Prefs.store.getBoolean("kaona.debug.simulateFree", false)

    fun setSimulatesFree(value: Boolean) {
        Prefs.store.edit().putBoolean("kaona.debug.simulateFree", value).apply()
        publish()
    }

    fun init(context: Context) {
        publish()
        val billing = BillingClient.newBuilder(context.applicationContext)
            .setListener { result, purchases -> onPurchases(result, purchases) }
            .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
            .enableAutoServiceReconnection()
            .build()
        client = billing
        billing.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(result: BillingResult) {
                if (result.responseCode != BillingClient.BillingResponseCode.OK) {
                    Diagnostics.log("store: setup ${result.responseCode} ${result.debugMessage}")
                    statusState.value = result.debugMessage.ifEmpty { "Google Play is not available." }
                    return
                }
                queryProduct()
                refreshPurchases()
            }

            override fun onBillingServiceDisconnected() {
                Diagnostics.log("store: disconnected")
            }
        })
    }

    private fun queryProduct() {
        val params = QueryProductDetailsParams.newBuilder()
            .setProductList(listOf(QueryProductDetailsParams.Product.newBuilder()
                .setProductId(PRO_ID)
                .setProductType(BillingClient.ProductType.INAPP)
                .build()))
            .build()
        client?.queryProductDetailsAsync(params) { result, found ->
            val product = found.productDetailsList.firstOrNull()
            details = product
            priceState.value = product?.oneTimePurchaseOfferDetails?.formattedPrice
            Diagnostics.log("store: ${if (product == null) 0 else 1} of 1 products available (${result.responseCode})")
            if (product == null) statusState.value = "Kaona Pro is not available yet."
            else statusState.value = null
        }
    }

    /** Asks Google Play what this account owns - also the "restore" of the iPhone. */
    fun refreshPurchases(onDone: ((Boolean) -> Unit)? = null) {
        val params = QueryPurchasesParams.newBuilder().setProductType(BillingClient.ProductType.INAPP).build()
        client?.queryPurchasesAsync(params) { result, purchases ->
            if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                owned = purchases.any { PRO_ID in it.products && it.purchaseState == Purchase.PurchaseState.PURCHASED }
                purchases.forEach(::acknowledge)
                publish()
            }
            onDone?.invoke(owned)
        } ?: onDone?.invoke(owned)
    }

    fun buy(activity: Activity) {
        val product = details ?: run {
            statusState.value = "Kaona Pro is not available yet."
            return
        }
        val params = BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(listOf(BillingFlowParams.ProductDetailsParams.newBuilder()
                .setProductDetails(product)
                .build()))
            .build()
        client?.launchBillingFlow(activity, params)
    }

    private fun onPurchases(result: BillingResult, purchases: List<Purchase>?) {
        Diagnostics.log("store: purchase update ${result.responseCode}")
        if (result.responseCode == BillingClient.BillingResponseCode.OK && purchases != null) {
            purchases.forEach(::acknowledge)
            if (purchases.any { PRO_ID in it.products && it.purchaseState == Purchase.PurchaseState.PURCHASED }) {
                owned = true
                publish()
            }
        } else if (result.responseCode == BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED) {
            refreshPurchases()
        }
    }

    /** Unacknowledged purchases are refunded after three days. */
    private fun acknowledge(purchase: Purchase) {
        if (purchase.purchaseState != Purchase.PurchaseState.PURCHASED || purchase.isAcknowledged) return
        val params = AcknowledgePurchaseParams.newBuilder().setPurchaseToken(purchase.purchaseToken).build()
        client?.acknowledgePurchase(params) { result ->
            Diagnostics.log("store: acknowledged ${result.responseCode}")
        }
    }

    private fun publish() {
        pro.value = owned || (BuildConfig.DEBUG && !simulatesFree)
    }
}
