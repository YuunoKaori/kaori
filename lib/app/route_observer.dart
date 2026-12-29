import 'package:flutter/material.dart';

/// Global route observer: lets pages refresh when a route pops back onto them
/// (e.g. Mis listas, Inicio and Catálogo reload their data / list badges
/// after returning from an anime detail page).
final RouteObserver<PageRoute<dynamic>> appRouteObserver =
    RouteObserver<PageRoute<dynamic>>();
