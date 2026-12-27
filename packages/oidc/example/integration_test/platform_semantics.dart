/// Keeps the platform from failing a test by turning semantics on during it.
library;

void guardPlatformSemantics({
  void Function(String line)? log,
  Duration poll = const Duration(milliseconds: 250),
}) {}
