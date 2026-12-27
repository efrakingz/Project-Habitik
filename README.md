# Habitik 🌿

Habitik es una aplicación móvil gamificada diseñada en **Flutter** que promueve
hábitos ecológicos y
sostenibles dentro del hogar. Conecta a los miembros de la familia bajo un mismo
grupo para competir
de manera colaborativa, registrar evidencias de sus acciones ecológicas,
realizar un seguimiento del
consumo de servicios públicos y aprender sobre el cuidado del medio ambiente a
través de juegos
interactivos.

La aplicación utiliza un backend en tiempo real para gestionar usuarios, racha
diaria, validaciones
y sincronización familiar.

## 🚀 Características Principales

- **Dashboard Familiar 🏠:** Visualiza el progreso del grupo familiar, nivel de
conciencia ecológica
  de cada miembro y racha colectiva.
- **Eco-Retos & Validaciones 🚿:** Misiones diarias y desafíos ecológicos. Los
miembros suben
  evidencias (fotos) y el Jefe de Familia aprueba o rechaza los retos para
liberar recompensas.
- **Trivia Infinita 🧠:** Juego interactivo de preguntas y respuestas sobre
ecología, reciclaje y
  sostenibilidad para ganar XP y monedas.
- **Eco-Puzzle 🎯:** Minijuego de clasificación de residuos donde los usuarios
aprenden a separar
  correctamente orgánicos, plásticos, papel, vidrio y residuos peligrosos.
- **Eco-Wordle 🔤:** Minijuego diario de adivinar palabras relacionadas al
ecosistema y la
  preservación ambiental con compra de pistas.
- **Seguimiento de Consumo (Luz y Agua) 📊:** Registro digital de boletas de
servicios con
  estadísticas del gasto familiar y establecimiento de metas de ahorro.
- **Tienda de Recompensas 🎁:** Los miembros canjean monedas acumuladas por
premios reales definidos
  dentro del núcleo familiar (ej. \"Tarde de películas\", \"Exención de lavar
platos\").
- **Sistema de Logros Dinámicos 🏆:** Desbloqueo automático de insignias y
recompensas al cumplir
  hitos clave (primer registro, racha de constancia, nivel 5, etc.).

## Desarrollo en el emulador Android

1. En Android Studio, abre **Device Manager** e inicia tu emulador.
2. En VS Code, selecciona el emulador en la barra de estado de Flutter y pulsa
   **F5** con la configuración **Habitik**. En Android Studio, selecciona el
   emulador y ejecuta `lib/main.dart` en modo **Debug**.
3. Mantén abierta la sesión de depuración y usa **Flutter: Hot Reload** en VS
   Code o **Hot Reload** en Android Studio después de cambiar código Dart.

También puedes iniciar la sesión desde la raíz del proyecto con
`flutter run -d <id-del-emulador>`. Usa `flutter devices` para consultar el ID y
pulsa `r` en la terminal de Flutter para aplicar los cambios.

Flutter compila e instala una versión de depuración al arrancar la sesión. El
hot reload aplica los cambios de Dart en la app abierta. Si cambias código
nativo de Android o la configuración de Gradle, reinicia la sesión.

Cada equipo usa su instalación local de Android SDK y Java. Si Flutter no
encuentra el JDK de Android Studio, revisa `flutter doctor -v` y configura la
ruta en tu instalación de Flutter con `flutter config --jdk-dir "<ruta-al-JDK>"`.
