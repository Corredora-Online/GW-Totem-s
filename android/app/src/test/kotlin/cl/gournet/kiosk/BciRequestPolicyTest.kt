package cl.gournet.kiosk

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class BciRequestPolicyTest {
    @Test fun probeAcceptsOnlyConntestWithoutFinancialFields() {
        assertNull(BciRequestPolicy.validate("probe", "{\"transactionType\":\"CONNTEST\"}", false))
        for (raw in listOf("{\"transactionType\":\"SALE\"}", "{\"transactionType\":\"CANCELLATION\"}", "{\"transactionType\":\"CONNTEST\",\"saleAmount\":1000}", "[]")) {
            assertNotNull(BciRequestPolicy.validate("probe", raw, false))
        }
    }

    @Test fun diagnosticBuildCannotSell() {
        assertNotNull(BciRequestPolicy.validate("sale", sale().toString(), false))
    }

    @Test fun enabledSaleRequiresCompleteValidatedFields() {
        assertNull(BciRequestPolicy.validate("sale", sale().toString(), true))
        for ((key, value) in listOf("saleAmount" to 0, "saleAmount" to 1.5, "saleTip" to 1, "sharesNumber" to 3, "mid" to "", "metadata" to "", "ticketValue" to "", "saleType" to "INVALID")) {
            assertNotNull(BciRequestPolicy.validate("sale", sale().put(key, value).toString(), true))
        }
    }

    @Test fun certificationSaleAllowsOnlyTheMatrixInstallmentScenario() {
        val request = sale().put("saleAmount", 21000).put("sharesNumber", 3)
        assertNotNull(BciRequestPolicy.validate("sale", request.toString(), true))
        assertNull(BciRequestPolicy.validate("sale", request.toString(), true, true))
        assertNotNull(BciRequestPolicy.validate("sale", request.put("mid", "2000").toString(), true, true))
    }

    @Test fun certificationCommandsRequireTheirExactSchemaAndFlags() {
        val renewal = JSONObject().put("transactionType", "KEYSRENEWAL").put("mid", "1000829")
        assertNotNull(BciRequestPolicy.validate("certification", renewal.toString(), true))
        assertNotNull(BciRequestPolicy.validate("certification", renewal.toString(), false, true))
        assertNull(BciRequestPolicy.validate("certification", renewal.toString(), true, true))
        assertNotNull(BciRequestPolicy.validate("certification", renewal.put("key", "unexpected").toString(), true, true))
        val returnRequest = JSONObject().put("transactionType", "RETURN").put("mid", "1000829")
            .put("returnAmount", 500).put("inputNumOperacion", "1796250728")
            .put("inputSerie", "1853638387").put("printOnPos", false)
        assertNull(BciRequestPolicy.validate("certification", returnRequest.toString(), true, true))
        assertNotNull(BciRequestPolicy.validate("certification", returnRequest.put("returnAmount", 0).toString(), true, true))
        assertNotNull(BciRequestPolicy.validate("certification", sale().toString(), true, true))
    }

    @Test fun financialResponseCannotValidateProbe() {
        assertFalse(BciRequestPolicy.isConnectionResponse(sale().put("responseCode", -1).toString()))
        assertFalse(BciRequestPolicy.isConnectionResponse("{\"responseCode\":0,\"operationId\":1}"))
        assertFalse(BciRequestPolicy.isConnectionResponse("{\"responseCode\":-1,\"transactionType\":\"SALE\"}"))
    }

    @Test fun documentedDiagnosticCodesBothWorkWithoutApprovingSale() {
        assertTrue(BciRequestPolicy.isConnectionResponse("{\"responseCode\":0}"))
        assertTrue(BciRequestPolicy.isConnectionResponse("{\"responseCode\":-1}"))
        assertFalse(BciRequestPolicy.isConnectionResponse("{\"responseCode\":5}"))
        assertFalse(BciRequestPolicy.isConnectionResponse("not json"))
    }

    private fun sale() = JSONObject().put("transactionType", "SALE").put("mid", "1000829")
        .put("saleAmount", 1000).put("ticketValue", "42").put("printOnPos", false)
        .put("saleType", "AFECTA").put("saleTip", 0).put("sharesNumber", 1)
        .put("metadata", "302ec8d7-eb0f-466e-bea4-1387d054a054")
}
