const docsOrigin = 'https://docs.heelerapp.com';
const siteOrigin = 'https://heelerapp.com';

export default {
  fetch(request) {
    const url = new URL(request.url);
    const origin = url.hostname === 'docs.heeler.bybee.dev' ? docsOrigin : siteOrigin;
    return Response.redirect(`${origin}${url.pathname}${url.search}`, 301);
  },
};
