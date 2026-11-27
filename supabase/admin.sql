-- Autoriza os administradores do painel BOX MD SURF.
-- Antes: Authentication > Users > Add user com cada e-mail (marque "Auto Confirm User").
-- Depois: rode este arquivo no SQL Editor.

insert into public.admins (user_id, email)
select id, email from auth.users
where lower(email) in ('boxmdsurfsite@gmail.com', 'boxmdsurfsiteofc@gmail.com')
on conflict (user_id) do nothing;

-- Conferência: deve listar os 2 e-mails acima, e nenhum outro.
select a.email, a.created_at from public.admins a;
