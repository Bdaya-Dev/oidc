// Throwaway RSA keys for tests only. They protect nothing.
//
// They are written out because generating a key pair in JavaScript takes longer
// than a test may run. 1024 bits keeps signing quick there.

/// A test key, with kid `k1`.
const testKeyA = <String, dynamic>{
  'kty': 'RSA',
  'alg': 'RS256',
  'use': 'sig',
  'key_ops': ['sign', 'verify'],
  'kid': 'k1',
  'n':
      'vlvCm5RMC44SZcY5IrUk8DujjG73WkyQdWkK2RuMj06PyUc0tQAAqWQ1MW4x0Z124x92KY_hL7Kas0r5h0EL8y7yAW0EeXTSZkk-7eg3XplP-SxtiteoHfEpM6A4k3glmkyh1SnjrChxZm5YTXyNFOEIR_N2fyL9VdGr5UrCEXM',
  'e': 'AQAB',
  'd':
      'iQM84IRt88cvoMd7Kmsdijgy8IqSSRFgzNFteHUmx6MxRRuWaUz2LPYuf0SkYQ6omrNzdljUKWOxi6lET0DXWtU_v_BsrJJqCZDFEV4Cs1FjhLWdZkyuAyz_DiogmC_xGBwd-mEmzlzna5yLr7YvKu4sfH58_IKSOj7laYYWN7E',
  'p':
      '3Rfh_5bSK1sIU-za1vHu3rLloeAgf0iBqOvcfL2EdRdhtdfPsnp2BMfBRqSR0aROciYd-Nw_jfRuaHcnDVMO6Q',
  'q':
      '3Gmj8zD2b05OVFLGGbW_a2KAYrvDU7Av1qvwCMUevJVnSw3TCvuQ071PXT_SCeZaoi7nintzJagWDOuxTJT7-w',
};

/// Another test key, with kid `k2`.
const testKeyB = <String, dynamic>{
  'kty': 'RSA',
  'alg': 'RS256',
  'use': 'sig',
  'key_ops': ['sign', 'verify'],
  'kid': 'k2',
  'n':
      '4p9FyrrCsQz_dP7kYqjkC6osDfxbKa5ch_HM0p0YeDZc6hXof1O-ODEo95weicfVFoeiH1tPvZ7Qlei_3sO3Ah7RcLnXcGbyvQCs3ZDwThUDLHYTPzqxFZeIbPLNHD_3eUMueUtc5PiJB0Hi36quLG1xUKugzz5m94Fa7v22x0M',
  'e': 'AQAB',
  'd':
      'QYON55eqJQj-6NGvMJ5mnsCpT7m-mQQhF-PdNJ3Zrxb4MWv39Kc-_HupvjtR0L8GaSb4xVveZ5D79_p7TWkDBHykmHQypvw9hYHxT0nA7nPNc30FdC3GRKadOKqIcR0xDL3_f7N3nsGvz4kofzCd50kXxaTigqVMjs_t8WFaNZE',
  'p':
      '8X_GbeQlsT1hPC0Wgd_U28aY54J7JagiRqmF4OqT73jd2xKqeTg6YdcKpVGBKUo_Q2ATIjZ4kGAeAmZ_ipM8XQ',
  'q':
      '8DrQoh2RlQeD7sfqXXVhBus-QyDXtk8nTGnX93ehLn71knqxnyhkhjrZAfZMvEnLnSYlqmH-lWQ3c8-Hl4TYHw',
};

/// A third test key: the kid of [testKeyA], a different key.
const testKeyC = <String, dynamic>{
  'kty': 'RSA',
  'alg': 'RS256',
  'use': 'sig',
  'key_ops': ['sign', 'verify'],
  'kid': 'k1',
  'n':
      'v28jh42ZXE4947whiuqVjBKw8KbuKC29nvggrMYpwquVSq9mZu-qOIvnpB3h-fr5W0h9tin0uk0WEgLWXag_z0ty91efktgrgzZGXyytM0KUWaJjIAc-L0vXwIXKwpGR_3PIUZVlABnUZS8dTlQ5LMfyjnQrovxeY9_ntJhQKDk',
  'e': 'AQAB',
  'd':
      'u176tajg3LowVYFEi4XETk_VJBcfr-_lU32l7bYgFcx_2ZQIdORMBgDZ_4bIMjd2beRsNyqlwNvGqGZij1Uo7fgmqCtLrWTEPH9EbJ-7F456HtFTYhfeMeyZ7NmxgPwJIPNJtM6xmEoRqmqYqsit2srd6qyq5gK-GmZifhYnEQE',
  'p':
      '8FMxX476RoM8u-8yZobxfxU8zr1ZA1AAUoZje45gPibQu3CiE8HBbnYMefnkeNCr5hOCzq23sF-nk8YMhfpf0Q',
  'q':
      'y-uYVlirNnFhJaReA1jTCr5Ih34UCunPb8i_0PDv_xtH5Jte666hgl_OJIMNxhQM2ynqoaV3WMgMN5Uw6reD6Q',
};
