# Keep OkHttp / usb-serial reflection & JSON classes intact
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn com.hoho.android.usbserial.**
-keep class com.hoho.android.usbserial.driver.** { *; }
