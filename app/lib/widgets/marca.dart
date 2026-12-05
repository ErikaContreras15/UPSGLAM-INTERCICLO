import 'package:flutter/material.dart';

import '../config.dart';

/// Colores de la interfaz oscura (estilo Instagram) con acentos UPS.
class Tema {
  static const fondo = Color(0xFF000000);
  static const superficie = Color(0xFF121212);
  static const borde = Color(0xFF262626);
  static const textoSuave = Color(0xFFA8A8A8);
  static const amarillo = Color(ColoresUps.amarillo);
  static const azulClaro = Color(0xFF4C7BD9);   // el azul UPS (#123672) casi no se ve sobre negro

  static const degradado = LinearGradient(
    colors: [amarillo, Color(0xFFF08A24), azulClaro],
    begin: Alignment.bottomLeft,
    end: Alignment.topRight,
  );
}

/// Nombre "UPSGlam" con letra estilizada y degradado amarillo → azul.
class LogoUpsGlam extends StatelessWidget {
  final double tamano;

  const LogoUpsGlam({super.key, this.tamano = 28});

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (r) => Tema.degradado.createShader(r),
      child: Text(
        'UPSGlam',
        style: TextStyle(
          fontSize: tamano,
          fontWeight: FontWeight.w800,
          fontStyle: FontStyle.italic,
          letterSpacing: -0.5,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// Avatar con la inicial del usuario y anillo de degradado (como las historias de Instagram).
class AvatarAnillo extends StatelessWidget {
  final String nombre;
  final double radio;
  final IconData? icono;      // si se da, se muestra en lugar de la inicial

  const AvatarAnillo({super.key, required this.nombre, this.radio = 16, this.icono});

  @override
  Widget build(BuildContext context) {
    final letra = nombre.isEmpty ? '?' : nombre[0].toUpperCase();
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Tema.degradado),
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: const BoxDecoration(shape: BoxShape.circle, color: Tema.fondo),
        child: CircleAvatar(
          radius: radio,
          backgroundColor: Tema.borde,
          child: icono != null
              ? Icon(icono, color: Tema.amarillo, size: radio)
              : Text(letra,
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: radio * 0.9)),
        ),
      ),
    );
  }
}

/// Datos SOLO VISUALES del perfil (nombre para mostrar, biografía e ícono).
/// No se guardan en la base de datos: se eligen según el usuario que inició sesión.
class PerfilVisual {
  final String nombre;
  final String bio;
  final IconData? icono;

  const PerfilVisual(this.nombre, this.bio, [this.icono]);

  static PerfilVisual de(String usuario, String correo) {
    final clave = '$usuario $correo'.toLowerCase();
    if (clave.contains('erika')) {
      return const PerfilVisual('Nasly Contreras', 'Computación Cuenca', Icons.computer);
    }
    if (clave.contains('jorge')) {
      return const PerfilVisual('Jor_pizarro', 'Computación Cuenca', Icons.computer);
    }
    return PerfilVisual(usuario, 'Imágenes procesadas en GPU');
  }
}

/// Reacciones con contexto (función novedosa). Además del ❤️, una por usuario y publicación.
/// 'quiero_ir' guarda la publicación en la lista personal "Quiero probar".
class TipoReaccion {
  final String id;
  final String emoji;
  final String texto;

  const TipoReaccion(this.id, this.emoji, this.texto);
}

const reaccionesContexto = [
  TipoReaccion('quiero_ir', '📍', 'Quiero ir'),
  TipoReaccion('me_inspira', '✨', 'Me inspira'),
  TipoReaccion('donde_es', '❓', '¿Dónde es?'),
  TipoReaccion('buen_vibe', '😎', 'Buen vibe'),
];
