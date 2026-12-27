package com.infowash.infowash

import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.LocationSettingsRequest
import com.google.android.gms.location.LocationSettingsStatusCodes
import com.google.android.gms.location.Priority
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.infowash.app/location_accuracy")
            .setMethodCallHandler { call, result ->
                if (call.method == "isOn") checkLocationAccuracy(result) else result.notImplemented()
            }
    }

    /**
     * Google 위치 정확도가 켜져 있는지 창을 띄우지 않고 알려 준다.
     * true면 geolocator가 창 없이 위치를 받고, false면 켤지 묻는 창을 띄운다. 모르면 null.
     */
    private fun checkLocationAccuracy(result: MethodChannel.Result) {
        // 없거나 오래된 Google Play 서비스에 물으면 업데이트 알림이 뜰 수 있다.
        val playServices = GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(this)
        if (playServices != ConnectionResult.SUCCESS) return result.success(null)

        // geolocator가 LocationAccuracy.high로 묻는 것과 같은 조건
        val request = LocationSettingsRequest.Builder()
            .addLocationRequest(LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 5000).build())
            .build()
        LocationServices.getSettingsClient(this).checkLocationSettings(request)
            .addOnSuccessListener { result.success(true) }
            .addOnFailureListener { error ->
                result.success(
                    when ((error as? ApiException)?.statusCode) {
                        LocationSettingsStatusCodes.RESOLUTION_REQUIRED -> false
                        // 바꿀 방법이 없는 휴대폰. geolocator도 창 없이 그대로 받는다.
                        LocationSettingsStatusCodes.SETTINGS_CHANGE_UNAVAILABLE -> true
                        else -> null
                    },
                )
            }
    }
}
