package cl.gournet.kiosk

import org.json.JSONObject

internal object BciRequestPolicy {
    private val uuid = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")

    /** Diagnostic requests cannot smuggle any financial command or amount. */
    fun validate(method: String, raw: String, salesEnabled: Boolean, certificationEnabled: Boolean = false): String? {
        if (method == "sale" && !salesEnabled) return "Esta candidata solo permite probar la conexión BCI. No se envió ningún cobro."
        return try {
            val json = JSONObject(raw)
            val keys = json.keys().asSequence().toSet()
            if (method == "probe") {
                if (json.optString("transactionType") != "CONNTEST" ||
                    !setOf("transactionType", "mid").containsAll(keys)) {
                    "La prueba BCI solo admite CONNTEST sin monto ni operación financiera."
                } else null
            } else if (method == "sale") {
                val allowed = setOf("transactionType", "mid", "saleAmount", "ticketValue", "printOnPos", "saleType", "saleTip", "sharesNumber", "metadata")
                val amount = json.opt("saleAmount")
                val tip = json.opt("saleTip")
                val shares = json.opt("sharesNumber")
                val certificationInstallments = certificationEnabled && json.optString("mid") == "1000829" &&
                    amount is Number && amount.toDouble() == 21000.0 && shares is Number && shares.toDouble() == 3.0
                if (keys != allowed || json.optString("transactionType") != "SALE" ||
                    !json.optString("mid").matches(Regex("[0-9]+")) ||
                    amount !is Number || amount.toLong() <= 0 || amount.toDouble() != amount.toLong().toDouble() ||
                    tip !is Number || tip.toDouble() != 0.0 || (shares !is Number || (shares.toDouble() != 1.0 && !certificationInstallments)) ||
                    !json.optString("ticketValue").matches(Regex("[0-9]{1,24}")) ||
                    !json.optString("metadata").matches(uuid) ||
                    json.opt("printOnPos") !is Boolean || json.optString("saleType") !in setOf("AFECTA", "EXENTA")) {
                    "Solicitud de venta BCI inválida. No se envió ningún cobro."
                } else null
            } else if (method == "certification" && certificationEnabled && salesEnabled) {
                if (isCertificationRequest(json, keys)) null else "Solicitud de certificación BCI inválida."
            } else "Operación BCI no soportada."
        } catch (_: Exception) { "Solicitud BCI inválida." }
    }

    private fun isCertificationRequest(json: JSONObject, keys: Set<String>): Boolean {
        if (json.optString("mid") != "1000829") return false
        val base = setOf("transactionType", "mid")
        val metadata = json.optString("metadata").matches(uuid)
        return when (json.optString("transactionType")) {
            "REPORTE" -> keys == base + setOf("reportType", "reportDay", "printOnPos", "metadata") &&
                json.optString("reportType") == "DETALLE" && json.optString("reportDay") == "ULTIMO" &&
                json.opt("printOnPos") == false && metadata
            "KEYSRENEWAL" -> keys == base
            "CANCELLATION" -> keys == base + setOf("operationId", "authorizationCode", "printOnPos", "metadata") &&
                json.optString("operationId").matches(Regex("[0-9]{10}")) &&
                json.optString("authorizationCode").matches(Regex("[A-Za-z0-9]{1,32}")) &&
                json.opt("printOnPos") == false && metadata
            "RETURN" -> {
                val amount = json.opt("returnAmount")
                keys == base + setOf("inputNumOperacion", "inputSerie", "returnAmount", "printOnPos") &&
                    json.optString("inputNumOperacion").matches(Regex("[0-9]{10}")) &&
                    json.optString("inputSerie").matches(Regex("[0-9]{10}")) &&
                    (amount is Int && amount > 0 || amount is Long && amount > 0) &&
                    json.opt("printOnPos") == false
            }
            else -> false
        }
    }

    fun isConnectionResponse(raw: String): Boolean = try {
        val json = JSONObject(raw)
        val code = json.opt("responseCode")?.toString()?.toIntOrNull()
        code in setOf(0, -1) &&
            (!json.has("transactionType") || json.optString("transactionType") == "CONNTEST") &&
            listOf("saleAmount", "authorizationCode", "operationId", "ticketValue", "saleBIN").none { json.has(it) }
    } catch (_: Exception) { false }
}
