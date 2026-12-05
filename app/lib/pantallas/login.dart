import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/marca.dart';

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
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(child: LogoUpsGlam(tamano: 52)),
                      const SizedBox(height: 4),
                      const Text('Filtros procesados en GPU',
                          textAlign: TextAlign.center, style: TextStyle(color: Tema.textoSuave)),
                      const SizedBox(height: 36),
                      if (_registro) ...[
                        TextField(
                          controller: _usuario,
                          decoration: const InputDecoration(hintText: 'Nombre de usuario'),
                        ),
                        const SizedBox(height: 10),
                      ],
                      TextField(
                        controller: _correo,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(hintText: 'Correo electrónico'),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _clave,
                        obscureText: true,
                        decoration: const InputDecoration(hintText: 'Contraseña'),
                        onSubmitted: (_) => _enviar(),
                      ),
                      const SizedBox(height: 20),
                      SizedBox(
                        height: 46,
                        child: FilledButton(
                          onPressed: _cargando ? null : _enviar,
                          child: _cargando
                              ? const SizedBox(
                                  height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : Text(_registro ? 'Registrarte' : 'Iniciar sesión'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Pie: cambiar entre registro e inicio de sesión, y el logo de la UPS
            const Divider(height: 1),
            TextButton(
              onPressed: _cargando ? null : () => setState(() => _registro = !_registro),
              child: Text.rich(TextSpan(children: [
                TextSpan(
                    text: _registro ? '¿Ya tienes cuenta? ' : '¿No tienes cuenta? ',
                    style: const TextStyle(color: Tema.textoSuave)),
                TextSpan(
                    text: _registro ? 'Inicia sesión' : 'Regístrate',
                    style: const TextStyle(color: Tema.amarillo, fontWeight: FontWeight.w700)),
              ])),
            ),
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
              child: Image.asset('assets/logo_ups.png', height: 30),
            ),
          ],
        ),
      ),
    );
  }
}
