/* Sets the theme before the first paint, so the page never flashes the other one. */
(function () {
  var root = document.documentElement, theme;
  try { theme = localStorage.getItem('pocket-theme'); } catch (error) { /* storage may be closed */ }
  root.dataset.theme = theme === 'light' || theme === 'dark' ? theme : (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light');
})();
