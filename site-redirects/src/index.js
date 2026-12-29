const docsOrigin = 'https://docs.heelerapp.com';
const siteOrigin = 'https://heelerapp.com';

function normalizePathname(pathname) {
  const trimmed = pathname.replace(/\/+$/, '') || '/';
  return trimmed.replace(/(?:\/index(?:\.html)?|\.html)$/i, '') || '/';
}

export default {
  fetch(request) {
    const url = new URL(request.url);
    const origin = url.hostname === 'docs.heeler.bybee.dev' ? docsOrigin : siteOrigin;
    const pathname = normalizePathname(url.pathname);
    return Response.redirect(`${origin}${pathname}${url.search}`, 301);
  },
};
