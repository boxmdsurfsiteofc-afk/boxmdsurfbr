-- Autoriza o único administrador do painel BOX MD SURF.
-- Antes: Authentication > Users > Add user com este e-mail (marque "Auto Confirm User").
-- Depois: rode este arquivo no SQL Editor.

insert into public.admins (user_id, email)
select id, email from auth.users where lower(email) = 'boxmdsurfsite@gmail.com'
on conflict (user_id) do nothing;

-- Conferência: deve listar exatamente 1 linha, com este e-mail.
select a.email, a.created_at from public.admins a;
