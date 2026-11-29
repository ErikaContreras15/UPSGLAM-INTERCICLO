import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Registro e inicio de sesión con Supabase Auth (correo y contraseña).
/// Al registrarse se envía el 'username'; el trigger de la base de datos crea el perfil.
class PantallaLogin extends StatefulWidget {
  const PantallaLogin({super.key});

  @override
  State<PantallaLogin> createState() => _PantallaLoginState();
}

class _PantallaLoginState extends State<PantallaLogin> {
  final _correo = TextEditingController();
  final _clave = TextEditingController();
  final _usuario = TextEditingController();
  bool _registro = false;
  bool _cargando = false;

  @override
  void dispose() {
    _correo.dispose();
    _clave.dispose();
    _usuario.dispose();
    super.dispose();
  }

  void _mostrar(String texto) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));
  }

  Future<void> _enviar() async {
    if (_cargando) return;                       // evita envíos duplicados
    final correo = _correo.text.trim();
    final clave = _clave.text;
    if (correo.isEmpty || clave.length < 6) {
      _mostrar('Ingrese el correo y una contraseña de al menos 6 caracteres.');
      return;
    }
    setState(() => _cargando = true);
    try {
      final auth = Supabase.instance.client.auth;
      if (_registro) {
        final usuario = _usuario.text.trim();
        await auth.signUp(
          email: correo,
          password: clave,
          data: {if (usuario.isNotEmpty) 'username': usuario},
        );
      } else {
        await auth.signInWithPassword(email: correo, password: clave);
      }
      // Si todo va bien, la Puerta (main.dart) muestra la app automáticamente.
    } on AuthException catch (e) {
      _mostrar(e.message);
    } catch (e) {
      _mostrar('Error: $e');
    } finally {
      if (mounted) setState(() => _cargando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colores = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Image.asset('assets/logo_ups.png', height: 70),
                const SizedBox(height: 16),
                Text('UPSGlam',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        color: colores.primary, fontWeight: FontWeight.bold)),
                const Text('Filtros procesados en GPU', textAlign: TextAlign.center),
                const SizedBox(height: 28),
                if (_registro) ...[
                  TextField(
                    controller: _usuario,
                    decoration: const InputDecoration(
                        labelText: 'Nombre de usuario', prefixIcon: Icon(Icons.alternate_email)),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _correo,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Correo', prefixIcon: Icon(Icons.email)),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _clave,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Contraseña', prefixIcon: Icon(Icons.lock)),
                  onSubmitted: (_) => _enviar(),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _cargando ? null : _enviar,
                  child: _cargando
                      ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(_registro ? 'Crear cuenta' : 'Iniciar sesión'),
                ),
                TextButton(
                  onPressed: _cargando ? null : () => setState(() => _registro = !_registro),
                  child: Text(_registro ? '¿Ya tienes cuenta? Inicia sesión' : '¿No tienes cuenta? Regístrate'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
