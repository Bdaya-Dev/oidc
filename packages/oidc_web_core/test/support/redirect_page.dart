import 'package:web/web.dart' as web;

/// The page apps take now, which loads the package's script, and the
/// self-contained one an app may still hold.
const redirectPages = [
  '../example/web/redirect.html',
  '../example/web/redirect_5x.html',
];

/// Runs the scripts of a loaded redirect page once more, after [setUp], and
/// completes when they have run. It never completes if a script of its own file
/// leaves the page first.
Future<void> runPageScripts(web.Document page, {String? setUp}) async {
  final scripts = page.querySelectorAll('script');
  if (setUp != null) {
    page.body!.append(page.createElement('script')..textContent = setUp);
  }
  for (var i = 0; i < scripts.length; i++) {
    final original = scripts.item(i)! as web.HTMLScriptElement;
    final copy = page.createElement('script') as web.HTMLScriptElement;
    if (original.src.isEmpty) {
      copy.textContent = original.textContent;
      page.body!.append(copy);
    } else {
      copy.src = original.src;
      final run = copy.onLoad.first;
      page.body!.append(copy);
      await run;
    }
  }
}
