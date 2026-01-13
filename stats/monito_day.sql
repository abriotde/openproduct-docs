-- ALTER TABLE public.stats_day ADD nb_producers_without_email int NULL;

Insert into stats_day(date, nb_producers, nb_producers_without_email, 
	nb_producers_without_address, duration_without_update)
 select CURRENT_DATE, count(*),
 	sum(case when (email is null or email='') then 1 else 0 end),
	sum(case when (city is null or city ='') or (latitude is Null or latitude=0) then 1 else 0 end),
	EXTRACT(DAY FROM NOW()-GREATEST(MAX(updated_at),max(created_at)))
 from producers 
 where status in ('actif', 'unknown', 'to-check')
 ON CONFLICT (date) DO UPDATE
 SET nb_producers=EXCLUDED.nb_producers,
	 nb_producers_without_email=EXCLUDED.nb_producers_without_email,
 	 nb_producers_without_address=EXCLUDED.nb_producers_without_address,
 	 duration_without_update=EXCLUDED.duration_without_update;
