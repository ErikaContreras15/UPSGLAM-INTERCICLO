/// Configuración de la app.
///
/// La clave PUBLICABLE de Supabase puede ir en la app: está pensada para clientes y solo
/// permite lo que dejan las políticas RLS (aquí: iniciar sesión y leer). La clave SECRETA
/// nunca va en la app: solo la tiene el backend (archivo .env del servidor).
class Config {
  
 
  static const supabaseUrl = 'https://ebbiijhqfpjrfpuxtfjl.supabase.co';
  static const supabasePublishableKey = 'sb_publishable_NRUEQoi0X9ORrG0tgnkWVQ_50DGEGW4';
  

  /// URL del backend WebFlux 
  /// (la IP de la laptop servidor cambia según la red WiFi).
  static const apiUrlPorDefecto = 'http://192.168.1.6:8080';
}

/// Colores institucionales UPS 
class ColoresUps {
  static const azul = 0xFF123672;
  static const amarillo = 0xFFF7BF1A;
}
